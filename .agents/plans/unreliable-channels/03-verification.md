# 03 - Verification

## Desktop Tests

Extend `tests/tests.nim` with focused blocks. Keep each block independent with
fresh reactors and ports.

### Message Channel Defaults

- Existing reliable sends produce `msg.channel == Reliable`.
- Existing tests that ignore `channel` continue to compile.

### Unreliable Send/Receive

- Establish a connection with one reliable message.
- Call `client.sendUnreliable(c2s, "snap")`.
- Tick client/server.
- Assert exactly one server message with:
  - `data == "snap"`
  - `channel == Unreliable`
  - `sequenceNum == 0`
  - `conn == server.connections[0]`

### Sequenced Send/Receive

- Establish a connection.
- Send several `sendUnreliableSequenced` messages.
- Assert received messages have `channel == UnreliableSequenced`.
- Assert `Message.sequenceNum` is the unreliable sequenced packet sequence.
- To avoid relying on UDP loopback ordering, either tick once per send or assert
  monotonicity of accepted values rather than completeness.

### Stale Sequenced Drop

Use `rawSend` from tests, which include `netty`, to craft sequenced packets:

1. Establish a connection and get `connId`.
2. Send sequenced packet with sequence 10.
3. Tick server and assert sequence 10 payload surfaces.
4. Clear tick messages.
5. Send sequenced packet with sequence 9.
6. Tick server and assert sequence 9 payload does not surface.

Also send another packet with sequence 10 after sequence 10 has been accepted
and assert the duplicate drops. Do not send all crafted datagrams before one
server tick; UDP delivery order would make that test nondeterministic.

### Oversize Payload Error

- Build strings of `maxUnreliablePayload() + 1` and
  `maxUnreliableSequencedPayload() + 1`.
- Assert the matching send proc raises `Defect`.
- Assert exactly-at-limit payloads are accepted and received intact.
- Repeat at least one at-limit delivery check with a non-default
  `debug.maxUdpPacket`, setting the same value on both sender and receiver.

### Unknown Connection Drop

- Craft `unreliableMagic` and `unreliableSequencedMagic` packets with a random
  `connId` before any reliable handshake.
- Tick server.
- Assert:
  - `server.newConnections.len == 0`
  - `server.connections.len == 0`
  - `server.messages.len == 0`

### Drop Rate Interaction

- Set sender or receiver `debug.dropRate = 1.0`.
- Send unreliable and sequenced unreliable packets.
- Assert they do not arrive.
- Reset drop rate to `0.0`.
- Send fresh unreliable and sequenced packets and assert those arrive.

Because `rawSend` applies one drop gate and `readParts` applies another, tests
should be explicit about whether they are exercising send-side or receive-side
loss.

### Activity Refresh

- Establish a connection.
- Advance `tickTime` while only unreliable or sequenced unreliable packets arrive
  from the peer.
- Assert the receiver does not time out while those packets continue.
- Stop traffic, advance beyond `connTimeout`, and assert timeout occurs.

### Read and Send Latency

- After fixing reliable `readLatency`, assert a reliable message is not surfaced
  until the receiver's tick time advances past the latency window.
- With `debug.sendLatency`, queue unreliable sends and assert no packet is
  delivered until the sender's tick time advances past the latency.
- With `debug.readLatency`, assert the receiver does not surface the message
  until its tick time advances past the latency.

### No Reliable Window Impact

- Set `client.maxInFlight` very small.
- Queue enough reliable data to saturate.
- Queue many unreliable packets.
- Tick.
- Assert `sendParts`, `stats.inFlight`, and `stats.saturated` reflect only the
  reliable queue.

### Mixed Traffic

- Queue a large reliable message plus a burst of unreliable and sequenced
  unreliable messages.
- Assert the reliable message eventually arrives intact and in order.
- Assert unreliable arrivals do not block reliable combine/retry behavior.

### Junk Data Still Green

- Keep the existing junk-data block.
- Add an empty datagram, short packets under 4 bytes, 4-byte
  `disconnectMagic`, unknown magic packets, and truncated new packet headers.
- Assert no new connection, no crash, no message.

### Threads Compile Check

- Compile `examples/chatclientthreads.nim` after adding `Channel` to catch any
  practical collision with Nim's threaded `system.Channel[T]`.

## Console Robustness Phase

Extend `examples/robustness_phases.nim` with phase E, inserted in
`runRobustness` between `phasePipelined` and `phaseTiming` so network phases
stay contiguous:

```text
phaseUnreliableSequenced
```

Suggested behavior:

1. Ensure the shared connection is established by the earlier phases.
2. Update `examples/server_robustness.nim` so it preserves channel for this
   phase:
   - reliable messages continue to echo with `server.send`;
   - `Unreliable` messages echo with `server.sendUnreliable`;
   - `UnreliableSequenced` messages echo with
     `server.sendUnreliableSequenced`.
   Add a comment that `TOTAL msgs=...` counts server-received messages; once
   unreliable echoing exists, server receive count and client receive count may
   legitimately diverge under loss.
3. Send 500 `sendUnreliableSequenced` payloads from the client.
4. Interleave periodic reliable pings through the same connection.
5. Drain by calling `c.tick()` directly and inspecting `c.messages`; do not use
   the existing `pump` helper because it returns only `seq[string]` and loses
   `Message.channel`.
6. For sequenced messages, assert `m.channel == UnreliableSequenced`, parse the
   sequence value from payload, and assert accepted values are monotonic.
7. For reliable pings, assert `m.channel == Reliable` and all reliable echoes
   still arrive in order.
8. Include an unreliable-only heartbeat subcase or desktop companion test to
   prove unreliable packets refresh `lastActiveTime`.
9. Report:
   - sent sequenced count
   - received sequenced count
   - stale/duplicate count observed by payload
   - reliable echo count
   - estimated loss percentage
   - server-received vs client-received unreliable counts, without treating the
     expected lossy mismatch as failure

The phase should accept packet loss for unreliable traffic, but fail on:

- non-monotonic sequenced payloads;
- reliable echo loss;
- reliable echo reorder;
- connection death.

Update comments in `examples/robustness_phases.nim`, the desktop robustness
client, and the 3DS/Vita client headers to mention the new phase. The same
shared phase file already runs on desktop, 3DS, and Vita, so no
platform-specific implementation is needed.

## Commands

Run the robustness server in a separate terminal because it loops forever.

Desktop:

```sh
# Terminal 1
nim c -r examples/server_robustness.nim

# Terminal 2
nim c -r tests/tests.nim
nim c examples/chatclientthreads.nim
nim c -r examples/client_robustness_desktop.nim
```

3DS:

```sh
scripts/build_3ds.sh examples/client_3ds_robustness.nim

# Separate host terminal
nim c -r examples/server_robustness.nim
```

Vita, if available:

```sh
scripts/build_vita.sh examples/client_vita_robustness.nim

# Separate host terminal
nim c -r examples/server_robustness.nim
```

kitty treats the branch as console-ready after at least one real console run
passes the extended robustness suite.
