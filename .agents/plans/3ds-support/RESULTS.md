# 3DS support — results

## Bar 1 — compile + link gate: PASS
`verify/ds3/spike.nim` and `examples/client_3ds.nim` cross-compile, link, and
package to valid `.3dsx` (devkitARM + libctru). Desktop `nimble test` green.
Spike findings: `verify/ds3/SPIKE-RESULTS.md`.

## Bar 2 — 3DS client <-> host converse: PASS (on hardware)
Verified on a real Nintendo 3DS (Luma3DS/Homebrew Launcher) on the LAN.

- Host server: `examples/server_lan.nim`, bound `0.0.0.0:1999`, machine `10.0.0.135`.
- 3DS client: `examples/client_3ds.nim` built with `ServerIp = "10.0.0.135"`,
  deployed to `sdmc:/3ds/netty_client.3dsx`.

Server log (the converse, both directions):
```
netty server listening on 0.0.0.0:1999
[new]  10.0.0.91:49586
GOT: hi from 10.0.0.91:49586
[dead] 10.0.0.91:49586
```
The 3DS top screen showed `REPLY: you said:hi` — the server's reply completed the
round trip. This exercises the full ds3 path end-to-end: acInit+socInit bring-up,
direct socket(,0) creation, the skip-bind client path, inet_aton+sendto (getaddrinfo
bypass), non-blocking raw recvfrom, and connId-based reply matching.

## On-device fix applied during bring-up
The first hardware run hit `bind() failed on 3DS`. Cause: SOCU rejects
`bind(INADDR_ANY:0)`; the libctru examples bind `gethostid()` on a specific port.
Fix: a UDP client (ephemeral port 0) skips the explicit bind entirely (sendto
auto-binds); `bindAny3ds` now binds `gethostid()` for the server case; 3DS socket
errors now include `errno`. RedOwl's "non-blocking recv" and "WiFi bring-up" risk
items both passed on device.

## Robustness (§07) — harness built; desktop-verified; on-device PENDING

Harness (per .agents/plans/3ds-robustness/): examples/robustness_phases.nim
(shared), examples/server_robustness.nim (verbatim echo + exact TOTAL),
examples/client_robustness_desktop.nim (host verifier), and
examples/client_3ds_robustness.nim (the 3DS run). All four §07 phases plus the
reviewer-caught fixes.

Desktop verification (client_robustness_desktop -> server_robustness, loopback):
```
large.500=PASS parts~2
large.1500=PASS parts~4
large.4096=PASS parts~9
pp.lockstep ok=300/300 lost=0 rttMs[min/avg/max]=2.0/2.9/5.1 endedBy=complete
pp.pipe recv=500/500 dupes=0 gaps=0 mism=0 endedBy=complete
timing wall=1.0s mono=1.0s monotonic=true
idle.heartbeat survived18s=true
idle.silentTimeoutS=10.0 (expect ~10)
idle.reconnect=PASS
OVERALL=PASS
```
Host corroboration agreed exactly: server `TOTAL msgs=809` = 3 large + 300
lock-step + 500 pipelined + 6 heartbeats. This empirically confirms the four
reviewer fixes (sequenceNum base, lastActiveTime timeout baseline, conn-ref
crash-safety, exact-TOTAL corroboration) work — the harness produces a
trustworthy verdict.

ON-DEVICE (3DS) ROBUSTNESS RUN: PASS — verified on a real 3DS (10.0.0.91) over
WiFi against the host echo server (10.0.0.135:1999).

Device sdmc:/netty_robustness.txt:
```
large.500=PASS parts~2 / large.1500=PASS parts~4 / large.4096=PASS parts~9
pp.lockstep ok=300/300 lost=0 rttMs[min/avg/max]=6.0/10.0/27.0 endedBy=complete
pp.pipe recv=500/500 dupes=0 gaps=0 mism=0 endedBy=complete
timing wall=1.0s mono=1.0s monotonic=true
idle.heartbeat survived18s=true
idle.silentTimeoutS=10.0 (expect ~10)
idle.reconnect=PASS
OVERALL=PASS
```
Host corroboration (two-signal, exact): server logged `TOTAL msgs=809` on the
shared connection = 3 large + 300 lock-step + 500 pipelined + 6 heartbeats, then
`TOTAL msgs=810` after the D3 reconnect (+1 "again"); `largest=4096`. Real WiFi
RTT (6-27 ms vs ~2 ms loopback) with zero loss/dupes/gaps confirms netty's
reliability layer holds on device, and `silentTimeoutS=10.0` confirms the device
clock drives netty's timeouts correctly.

All four §07 robustness checks: PASS on hardware.
