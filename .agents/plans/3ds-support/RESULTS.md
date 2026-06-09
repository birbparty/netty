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
