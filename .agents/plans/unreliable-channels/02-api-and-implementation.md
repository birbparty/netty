# 02 - API and Implementation

## Public API

Add these exports to `src/netty.nim`:

```nim
func maxUnreliablePayload*(reactor: Reactor): int
func maxUnreliableSequencedPayload*(reactor: Reactor): int
proc sendUnreliable*(reactor: Reactor, conn: Connection, data: string)
proc sendUnreliableSequenced*(reactor: Reactor, conn: Connection, data: string)
```

Both send procs should:

- assert `reactor.id == conn.reactorId`;
- assert or raise on empty data consistently with `send` (`divideAndSend`
  currently asserts non-empty);
- raise `Defect` for oversize data;
- queue for the next `tick`, so `DebugConfig.sendLatency` applies naturally;
- avoid mutating reliable flow-control stats.

Suggested oversize failure:

```nim
if data.len > reactor.maxUnreliablePayload():
  raise newException(Defect, "netty: unreliable payload exceeds maximum")
```

Use the sequenced maximum for `sendUnreliableSequenced`.

## Sending

Add a `sendNeededUnreliablePackets` proc and call it from `tick` near
`sendNeededParts`:

```nim
reactor.sendNeededParts()
reactor.sendNeededUnreliablePackets()
reactor.readParts()
```

For each connection, flush queued unreliable packets whose
`queuedTime + debug.sendLatency <= reactor.time`.

Build packets with `newStringOfCap(totalHeader + data.len)`, add the selected
magic, `connId`, optional sequence number, and data, then call `rawSend`.

Remove each queued packet after the single send attempt, even if `rawSend` drops
or catches a socket error. That is the fire-and-forget contract.

## Receiving

Keep all socket receive mechanics inside `readParts`; do not touch
`ctru3ds.nim` or `vitanet.nim`.

Refactor `readParts` conceptually into:

1. receive bytes from the platform-specific socket path;
2. reject packets smaller than the 4-byte magic;
3. inspect `magic`; handle `disconnectMagic` and `punchMagic` here, before
   connection resolution and the receive-side drop gate, preserving existing
   behavior;
4. apply the per-magic header-size guard;
5. resolve connection according to packet type;
6. apply receive-side `dropRate`;
7. set `lastActiveTime`;
8. dispatch reliable, ack, unreliable, sequenced, unknown.

Important details:

- Check `byteLen < 4` before reading the magic. The current junk-data test sends
  `"asdf"` and should stay safe, but this makes the parser correct for shorter
  garbage.
- `disconnectMagic` and `punchMagic` have shorter headers than reliable parts;
  preserve their existing behavior, but guard their field reads.
- Per-magic minimums before reading fields:
  - magic dispatch: `byteLen >= 4`
  - disconnect: `byteLen >= 8`
  - punch: `byteLen >= 4`
  - reliable part or ack: `byteLen >= reliableHeaderSize`
  - unreliable: `byteLen >= unreliableHeaderSize`
  - unreliable sequenced: `byteLen >= unreliableSequencedHeaderSize`
- Malformed packets should `continue` to the next datagram, not `break` out of
  the receive loop.
- For reliable parts, require `byteLen >= reliableHeaderSize`.
- For unreliable packets, require `byteLen >= unreliableHeaderSize`.
- For unreliable sequenced packets, require `byteLen >=
  unreliableSequencedHeaderSize`.
- Read payloads with explicit count arguments, for example
  `buf.readStr(unreliableHeaderSize, byteLen - unreliableHeaderSize)`.
- For unknown magic, discard.

## Read Latency

Reliable data is intended to use `ackedTime` as a receive timestamp, but the
current `read` implementation has a debug-path bug: if a part has not satisfied
`ackedTime + debug.readLatency <= reactor.time`, the loop breaks while `good`
remains true, so the message can still be delivered immediately. Fix that branch
to return without delivery before adding latency support for the new channels.

For unreliable channels, use one of these implementation shapes:

- Preferred: queue inbound unreliable messages with `receivedTime` and release
  them in `combineParts` after `readLatency`.
- Simpler: append immediately when `debug.readLatency == 0`, otherwise queue in
  the same inbound structure.

Use one inbound queue to avoid duplicating the latency check:

```nim
type
  PendingMessage = object
    msg: Message
    receivedTime: float64

Connection = ref object
  ...
  recvMessages: seq[PendingMessage]
```

Reliable `read(conn)` can continue returning immediate `Message` values. The
unreliable receive path adds `PendingMessage` values. Then `combineParts` drains
both:

1. drain reliable in-order messages as today;
2. drain pending unreliable messages whose `receivedTime + readLatency <= time`.

This preserves reliable ordering without imposing ordering between reliable and
unreliable channels. Cross-channel ordering is not part of the contract.

After the reliable `readLatency` fix, tests should pin the same debug behavior
for reliable and unreliable messages.

## Stats

Do not count unreliable payloads in:

- `conn.stats.inQueue`
- `conn.stats.inFlight`
- `conn.stats.saturated`
- reliable latency samples

Count unreliable bytes in `throughputTs` only if the implementation deliberately
redefines throughput as all outbound payload bytes. The safer scoped change is
to leave `throughputTs` reliable-only and document that in the API notes. The
request permits either, but mixing semantics silently will make existing stats
harder to interpret.

## Documentation

Update README or API comments to state:

- unreliable sends are single-packet only;
- packets may duplicate, reorder, or drop;
- sequenced packets drop stale sequence numbers per connection;
- packets sent before the remote side has established the connection may be
  dropped;
- `maxUnreliablePayload` and `maxUnreliableSequencedPayload` are the sizing
  APIs kitty should use;
- consumers that also use Nim's threaded `system.Channel[T]` can qualify the
  enum as `netty.Channel`.
