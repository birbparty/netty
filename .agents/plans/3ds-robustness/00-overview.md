# §00 — Overview

## Goal

Empirically validate, **on a real 3DS over WiFi**, that netty's reliability layer
behaves under load — the four §07 checks the basic converse skipped — and fold in
the three minor polish items. No changes to netty's protocol or ds3 socket layer;
this is a test harness (two example programs + a config-file read) plus docs.

## The two-signal verification model

Every phase must be confirmed by **two independent signals that agree**, mirroring
configy's hardware-gate approach and the §07 honesty discipline:

1. **On-device:** the test client prints per-phase PASS/FAIL + metrics to the top
   screen *and* writes a machine-readable `sdmc:/netty_robustness.txt` (key=value
   lines). The host reads that file back from the SD card after the run.
2. **Host-side:** the echo server (`server_robustness.nim`) logs structured events
   — connections, total messages echoed, total bytes, largest single message, any
   dead-connection events — which must corroborate the device's claims.

A phase is PASS only when both agree (e.g. device says "sent 500, recv 500, all in
order" *and* the host logged "echoed 500 messages"). Disagreement = FAIL to
investigate, never a silent pass.

## Grounded API facts (verified in src/netty.nim — do not re-derive)

These shape the harness; getting them right up front avoids a hallucinated-API
rewrite later (per the plan-grounding discipline):

- **`Reactor.time` is PRIVATE** (`time: float64`, no `*`, line 39). The test
  **cannot** read it. Timing samples use `epochTime()` / `getMonoTime()` from
  `std/times` / `std/monotimes` directly. netty itself sets `reactor.time =
  epochTime()` each tick (line 394), so sampling `epochTime()` observes the same
  clock that drives ACK/resend/timeout.
- **`Message.sequenceNum*` IS exported** (line 83) — the per-connection,
  monotonically increasing message number. This is the primary tool for verifying
  in-order / no-dup / no-loss on the receive side.
- **`Connection.lastActiveTime*` IS exported** (line 60); **`Connection.stats*`**
  (`inFlight`, `inQueue`, `saturated`, `latencyTs`, `throughputTs`) IS exported
  (lines 48-59). Useful for observing liveness and flow-control on device.
- **`Reactor.deadConnections*` / `newConnections*` / `messages*`** are the per-tick
  event lists (lines 43-46). The idle/timeout phase watches `deadConnections`.
- **No automatic keepalive.** `timeoutConnections` (lines 399-408) marks a
  connection dead when `lastActiveTime + connTimeout(10s) <= time`;
  `lastActiveTime` updates when **any** packet is received — data or ACK
  (readParts, line 347, above the `partMagic` branch). So a truly idle connection
  **times out by design** — the idle test must assert the *correct* behaviour
  (survives under heartbeat; dies at ~10 s when silent), not "never times out."
  See §04.
- **`defaultMaxUdpPacket = 508 - headerSize(16) = 492`** bytes payload per UDP
  datagram (lines 11/14). A message > 492 B fragments into parts.
- **`defaultMaxInFlight = 25_000`** bytes (line 15) — the flow-control window the
  pipelined sub-phase pushes against.
- **Echo semantics:** `server.send(conn, data)` queues `data`; the client receives
  it reassembled in `client.messages`. For byte-exact verification the server must
  echo `msg.data` **verbatim** — the existing `server_lan.nim` prepends
  `"you said:"`, which breaks integrity/sequence checks, so the harness needs a
  pure-echo server (§01).
- **`sdmc:/` file I/O works on device** (configy verified read+write against the
  libctru sdmc devoptab). The client reads `sdmc:/netty_server.txt` for the host
  IP and writes `sdmc:/netty_robustness.txt`; both via Nim `readFile`/`writeFile`.

## What this plan deliberately does NOT do

- No changes to `src/netty.nim` or `src/netty/ctru3ds.nim` (the port is done and
  hardware-verified). If a robustness run *finds* a real ds3 bug, that becomes a
  separate fix — flag it, don't fold a silent change into the harness.
- No DNS / no IPv6 / no Vita.

## Sequencing

1. §01 harness design (client phase-machine + echo server + protocol).
2. §02–§04 the four phases (independent; can be built/tested incrementally — a
   partial client that runs only Phase A is still a valid on-device test).
3. §05 result reporting (the artifact + host corroboration + PASS/FAIL rollup).
4. §06 config + polish (server IP file, SMDH, README).
5. §07 the build/run/read-back procedure.
6. §08 task graph.

## Files this plan adds/touches

- `examples/server_robustness.nim` (new) — verbatim echo + structured logging.
- `examples/client_3ds_robustness.nim` (new) — the phase machine (the existing
  `client_3ds.nim` stays as the minimal smoke client).
- `scripts/build_3ds.sh` (maybe touch) — optional `--smdh` if tools/icon present.
- `verify/ds3/README.md` / `.agents/plans/3ds-support/RESULTS.md` (touch) — record
  the robustness PASS.
- `README.md` (touch) — a 3DS pointer (polish).
- Optional `assets/` icon for SMDH.
