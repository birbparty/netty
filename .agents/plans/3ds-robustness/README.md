# Plan: 3DS robustness validation for netty

Close out the §07 robustness checks from the 3DS port — the parts that the
single-packet "hi" converse did **not** exercise — with a richer on-device test
harness, plus the minor polish items (configurable server IP, SMDH icon, README
pointer).

## Why this plan exists

`.agents/plans/3ds-support/` got netty conversing on real hardware (Bar 2 PASS),
but only one tiny message round-tripped. netty's *value* is its reliability layer
— fragmentation, ACK/resend, in-order delivery, time-based timeouts — and **none
of that is tested on device**. This plan builds a test client + echo server that
drive those paths and produce a verifiable PASS/FAIL, on the 3DS screen *and* in
a machine-readable artifact the host can read back.

## What gets validated (the four §07 items)

1. **Large message (>492 B)** — netty's own fragmentation + reassembly over WiFi.
2. **Sustained ping-pong** — many packets: no loss, no dupes, in-order, no stall.
3. **Timing sanity** — the 3DS clock advances at wall-clock rate (netty's
   ACK/resend/timeout logic is meaningless otherwise).
4. **Idle / timeout / reconnect** — connection survives under heartbeat, times out
   at ~10 s when truly silent (by design), and reconnects cleanly.

## Read in order

| Doc | What |
|---|---|
| [00-overview.md](00-overview.md) | Goals, the two-signal verification model, grounded API facts, scope |
| [01-harness-design.md](01-harness-design.md) | The phase-machine client + dumb echo server; message protocol; how in-order/loss/dup is detected |
| [02-large-message.md](02-large-message.md) | Phase A: multi-part payload, integrity check, what netty internals it exercises |
| [03-sustained-pingpong.md](03-sustained-pingpong.md) | Phase B: lock-step + pipelined; counts, ordering via `msg.sequenceNum`, stall detection |
| [04-timing-and-idle.md](04-timing-and-idle.md) | Phase C (clock advance) + Phase D (heartbeat survival, ~10 s timeout, reconnect) — reframed around netty's no-keepalive design |
| [05-result-reporting.md](05-result-reporting.md) | `sdmc:/` result file format, on-screen output, host-log corroboration, PASS/FAIL aggregation |
| [06-config-and-polish.md](06-config-and-polish.md) | Server IP via `sdmc:/netty_server.txt`; optional SMDH icon; top-level README pointer |
| [07-build-run-procedure.md](07-build-run-procedure.md) | Exact build/deploy/run/read-back steps + triage |
| [08-task-graph.md](08-task-graph.md) | Sequencing / beads breakdown |

## Definition of done

A single on-device run of `netty_robustness.3dsx` against the host echo server
reports **PASS** for all four phases, with the device's `sdmc:/` result file and
the host server log **in agreement** (counts, byte totals, largest message). Bar
for "verified" stays empirical and on-hardware — see
[05](05-result-reporting.md)/[07](07-build-run-procedure.md).

## Scope

Validation + minor polish only. **No protocol changes to netty**, no new ds3
socket code beyond what already shipped (the harness is examples + a config read).
Vita remains out of scope.
