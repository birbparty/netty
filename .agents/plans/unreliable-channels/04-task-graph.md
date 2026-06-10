# 04 - Task Graph

Suggested implementation breakdown. The protocol/API work is the critical path;
the console phase can land after desktop tests prove the transport behavior.

```bash
API=$(bd create "Add Channel enum and Message.channel" \
  -d "In src/netty.nim add exported Channel enum {Reliable, Unreliable, UnreliableSequenced}; add channel*: Channel to Message. Ensure reliable read path sets Reliable explicitly or relies on default with tests." \
  -p 0 -l impl -t feature --silent)

WIRE=$(bd create "Add unreliable packet magics, header constants, and payload limit funcs" \
  -d "Add unreliableMagic/unreliableSequencedMagic, reliableHeaderSize/unreliableHeaderSize/unreliableSequencedHeaderSize, maxUnreliablePayload*, maxUnreliableSequencedPayload*. Preserve reliable header wire format." \
  -p 0 -l impl -t feature --silent)

QUEUE=$(bd create "Queue and flush outbound unreliable packets" \
  -d "Add UnreliablePacket queue to Connection; implement sendUnreliable* and sendUnreliableSequenced* with oversize Defect and sendLatency; add sendNeededUnreliablePackets after sendNeededParts in tick. Do not mutate reliable inQueue/inFlight/saturated." \
  -p 0 -l impl -t feature --silent)

RECV=$(bd create "Receive unreliable and sequenced packets in readParts" \
  -d "Parse by byteLen; guard per-magic minimum sizes including disconnect >=8; drop unknown connId; apply receive dropRate; refresh lastActiveTime; queue pending messages with receivedTime for readLatency; implement latest-wins sequenced drop. Keep unknown magic graceful and no shim changes." \
  -p 0 -l impl -t feature --silent)

GUARDS=$(bd create "Harden packet framing guards and reliable readLatency" \
  -d "Before field reads, guard magic >=4, disconnect >=8, reliable/ack >=16, unreliable >=8, sequenced >=12; malformed packets continue to next datagram. Fix reliable readLatency to return instead of delivering early. Use count-based readStr forms for clarity, not because existing buf.len parsing is buggy. Existing junk-data test must stay green." \
  -p 0 -l impl -t bug --silent)

TESTS=$(bd create "Add desktop unreliable channel tests" \
  -d "Cover reliable Message.channel, new Message.sequenceNum semantics, unreliable send/recv, sequenced latest-wins with deterministic stale/duplicate checks, oversize errors, at-limit delivery, unknown connId drop, dropRate with fresh post-reset sends, send/read latency, lastActiveTime refresh, no maxInFlight impact, mixed reliable/unreliable traffic, and junk/truncated packets." \
  -p 0 -l testing -t task --silent)

ROBUST=$(bd create "Add robustness phase for sequenced unreliable traffic" \
  -d "Extend examples/server_robustness.nim to echo by msg.channel and document TOTAL semantics under unreliable loss. Extend examples/robustness_phases.nim with phase E between phasePipelined and phaseTiming, sending 500 sequenced unreliable packets alongside reliable pings; drain c.messages directly, assert received channel == UnreliableSequenced and payloads monotonic, reliable traffic unaffected, activity refresh covered, and report loss percentage. Update desktop/3DS/Vita client headers." \
  -p 1 -l testing -t task --silent)

DOCS=$(bd create "Document unreliable channel API and pre-establishment drop behavior" \
  -d "Update README/API comments with sendUnreliable*, sendUnreliableSequenced*, payload limit funcs, single-packet rule, latest-wins semantics, and note that pre-establishment unreliable packets may be dropped by the remote." \
  -p 2 -l docs -t task --silent)

RESPONSE=$(bd create "Write kitty-facing response with decisions and pinnable ref" \
  -d "Respond to ~/.agents/projects/netty/requests/2026-06-09-unreliable-channels-for-kitty.md or its expected response location with confirmed decisions: unknown connId drops, pre-establishment unreliable may drop, sequencing is implemented in transport, and the branch/tag/commit kitty can pin." \
  -p 1 -l docs -t task --silent)

VERIFY=$(bd create "Run desktop and one-console verification" \
  -d "Run nim c -r tests/tests.nim and desktop robustness. Build/run either 3DS or Vita robustness client against server_robustness and record real PASS/FAIL metrics for kitty." \
  -p 0 -l testing -t task --silent)

bd dep add $WIRE $API
bd dep add $QUEUE $WIRE
bd dep add $RECV $WIRE
bd dep add $RECV $API
bd dep add $GUARDS $RECV
bd dep add $TESTS $QUEUE
bd dep add $TESTS $RECV
bd dep add $TESTS $GUARDS
bd dep add $ROBUST $QUEUE
bd dep add $ROBUST $RECV
bd dep add $DOCS $QUEUE
bd dep add $DOCS $RECV
bd dep add $VERIFY $TESTS
bd dep add $VERIFY $ROBUST
bd dep add $RESPONSE $DOCS
bd dep add $RESPONSE $VERIFY
```

## Critical Path

`API -> WIRE -> QUEUE/RECV/GUARDS -> TESTS -> ROBUST -> VERIFY -> RESPONSE`

`GUARDS` is listed separately because it is a pre-existing remote-crash and
debug-latency fix in the same dispatch code, but it should be implemented with
`RECV` before tests are expanded.

## Review Checklist

- No edits to `src/netty/ctru3ds.nim` or `src/netty/vitanet.nim`.
- Reliable packet format is unchanged.
- Unreliable packets never create a connection.
- New `Message.sequenceNum` semantics are documented and tested.
- `dropRate`, `sendLatency`, and `readLatency` affect unreliable traffic.
- Reliable `readLatency` is fixed and pinned by tests.
- Unreliable packets refresh `lastActiveTime` for known connections.
- Unreliable traffic does not consume reliable flow-control window.
- Unknown and truncated packets are ignored without crashing.
- Robustness phase verifies console receive of `UnreliableSequenced`, not only
  console send.
- Kitty-facing response records decisions and the pinnable branch/tag/commit.
