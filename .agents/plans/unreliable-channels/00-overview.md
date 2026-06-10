# 00 - Overview

## Current State

`src/netty.nim` exposes one delivery mode: reliable, ordered messages over UDP.
The path is:

1. `send` calls `divideAndSend`.
2. Data is fragmented into `Part` values using `partMagic`.
3. `sendNeededParts` transmits parts, bounded by `maxInFlight`.
4. `readParts` acks `partMagic` packets and stores parts in `conn.recvParts`.
5. `combineParts` releases only the next `conn.recvSequenceNum`.

This is correct for control traffic, but it creates head-of-line blocking and
retransmission waste for latest-only game snapshots.

## Scope

Add exactly these channels:

- `Reliable`: existing path, exposed as the default `Message.channel`.
- `Unreliable`: a single packet carrying `connId` and payload.
- `UnreliableSequenced`: a single packet carrying `connId`, a 32-bit sequence,
  and payload; receivers drop stale sequence numbers.

Out of scope:

- `ReliableUnordered`.
- Unreliable fragmentation.
- Congestion control for unreliable traffic.
- Any platform-shim change.
- Wire compatibility with old peers beyond graceful unknown-magic ignoring.

## Grounded Decisions

- New packet kinds use new magic values beside `partMagic`, `ackMagic`,
  `disconnectMagic`, and `punchMagic`.
- Unknown `connId` on unreliable packets is dropped. It does not create a
  connection.
- Client-side `sendUnreliable` before the peer has accepted the connection is
  allowed to send because `connect` creates a local `Connection` immediately.
  The remote side will drop it until a reliable sequence 0 part establishes the
  connection. Document this as "may be dropped before establishment".
- Unreliable packets refresh `lastActiveTime` only after resolving to a known
  connection and passing simulated receive drop.
- `DebugConfig.dropRate`, `readLatency`, and `sendLatency` apply to the new
  channels. `rawSend` already applies a send-side drop; `readParts` applies a
  receive-side drop. The unreliable receive path must use the same receive-side
  drop gate and must delay delivery until `readLatency` has elapsed.
- Unreliable traffic does not change `sendParts`, `recvParts`, `inFlight`, or
  `saturated`.

## Existing-Code Fixes

Two small parser/debug fixes should land with the feature because the new packet
dispatch touches the same code:

- Guard packet reads before inspecting fields. A zero-length UDP datagram can
  currently reach `buf.readUint32(0)`, and a 4-to-7-byte datagram beginning with
  `disconnectMagic` can reach `buf.readUint32(4)`. Those are remote-crash bugs,
  not just parsing polish.
- Fix reliable `readLatency`. `read()` currently breaks out of its validation
  loop when a part is not old enough, but then still delivers the message
  because `good` remains true. Change that branch to return without delivery.

Do not describe the reliable payload extraction as a bug. `recvFrom` and the
console shims already set `buf.len` to the received byte count, and
`binny.readStr` takes a count that clamps to the string length. For clarity, new
packet parsing should still use explicit count-based reads:

```nim
part.data = buf.readStr(reliableHeaderSize, byteLen - reliableHeaderSize)
```
