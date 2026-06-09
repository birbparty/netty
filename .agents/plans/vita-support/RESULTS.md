# Vita support — RESULTS

Tracks what has actually executed. Updated as bars are run.

## Bar 1 — compile + link gate: **PASS** (2026-06-08)

netty cross-compiles for the PS Vita via VitaSDK (`arm-vita-eabi-gcc 15.2.0`) using
**Path B** (direct `sceNet` FFI), and packages into a loadable `.vpk`.

- `nim c -d:vita -d:release verify/vita/spike_scenet.nim` → links, `vita-elf-create`
  succeeds (396 KB `.velf`).
- `scripts/build_vita.sh examples/client_vita.nim` → builds `client_vita.vpk`
  (`eboot.bin` + `sce_sys/param.sfo`, TITLE_ID `NETY00001`); `vita-elf-create`
  consumed the mandatory `-Wl,-q` relocations without complaint.
- **No regressions:** desktop `nimble test` passes; 3DS `scripts/build_3ds.sh
  verify/ds3/spike.nim` still builds a `.3dsx` (shared socket sites are 3-way
  `when ds3 / vita / else`).

### Path A vs Path B — decided: **Path B**

- Path A (`import netty` under `-d:vita`, desktop `std/net` path) **fails to
  compile**: `nativesockets`' `createNativeSocket`/`toInt` reference `SOCK_CLOEXEC`,
  `IPPROTO_RAW`, `IPPROTO_ICMPV6`, none defined in VitaSDK newlib.
- A direct BSD-symbol probe showed `socket`/`bind`/`sendto`/`recvfrom`/`getaddrinfo`
  *do* link, so Path A's blocker is purely the `createNativeSocket` compile surface
  — but the BSD wrappers still need `sceNetInit`, and the runtime reliability of
  Vita's newlib BSD layer is the historically-incomplete surface to avoid.
- Path B is self-contained, scene-standard, and mirrors `src/netty/ctru3ds.nim`
  1:1. Decision is unambiguous. Full record in `verify/vita/SPIKE-RESULTS.md`.

### Link facts that landed in `nim.cfg` (beyond the plan's predictions)

- `--passC:"-DSOCK_CLOEXEC=0 -DIPPROTO_RAW=255 -DIPPROTO_ICMPV6=58"` — the Vita
  analogue of the 3DS `-DAF_UNIX=1` (netty imports `nativesockets` unconditionally).
- `-lpthread` **required**: `std/exitprocs` (the `addExitProc` teardown hook)
  references `pthread_mutex_*` even under `--threads:off`. VitaSDK ships a real
  `libpthread.a`.
- `-lrt` **fires** (via `std/os`→`times`); VitaSDK has no `librt.a`, so
  `scripts/build_vita.sh` creates an empty one (must not shadow `clock_gettime`).
- `-ldl` resolves against the SDK's real `libdl.a` — **no stub** (opposite of 3DS).

### Implementation note — `psvDebugScreen` vendoring deviation

The §06 plan (following the inputty recipe) assumed `debugScreen.h` unconditionally
`#include`s `debugScreen.c`. This VitaSDK's version only does so under
`DEBUG_SCREEN_CODE_INCLUDE`; otherwise the header is prototypes-only. The shim
`examples/vita_debugscreen.c` therefore `#include`s `debugScreen.c` **directly**
(it pulls its own header + `debugScreenFont.c`), plus a leading `#include <stdint.h>`
(the headers use `uint32_t` without including it). Single-TU, no duplicate symbols.

## Bar 3 — physical PS Vita converse: **PASS** (2026-06-09) — definition of done

A `.vpk` built by `scripts/build_vita.sh`, copied to the memory card
(`ux0:/client_vita.vpk` + `ux0:data/netty_server.txt` → `10.0.0.135:1999`),
installed via VitaShell, and launched on a **physical PS Vita** completed the full
netty round-trip over real WiFi.

Evidence — host `examples/server_lan.nim` (bound `0.0.0.0:1999`, firewall off) log:

```
[new] 10.0.0.220:57361
GOT: hi from 10.0.0.220:57361
[dead] 10.0.0.220:57361
```

- `10.0.0.220` is the Vita (distinct from this host at `10.0.0.135`).
- **Inbound** confirmed server-side: `GOT: hi from 10.0.0.220` — the Vita's
  `sceNet` UDP reached the host.
- **Outbound** confirmed on-device: the Vita screen showed `REPLY: you said:hi`
  (operator-observed).
- `[dead]` shows a clean disconnect.

This empirically retires the runtime risks the link gate could not: `sceNetInit`
+ WiFi link-up succeed, `SO_NBIO` non-blocking recv drains correctly, the clock
advances (the empty `librt.a` stub did **not** shadow `clock_gettime` — no
spurious ~10 s timeout), and the `-Wl,-q` relocations load correctly on a real
(non-link-base) loader. The host half was independently validated first by a
host-to-host netty converse against `10.0.0.135:1999` (`CLIENT GOT REPLY: you
said:hi`), isolating the test to the Vita client path.

Scope of this PASS: the **basic converse** (connect + send + reply). Robustness
follow-ups are recorded below.

## Robustness suite — physical PS Vita: **PASS** (2026-06-09)

The four §07 robustness phases ran on a physical PS Vita
(`examples/client_vita_robustness.nim`, TITLE_ID `NETY00002`) against the
verbatim-echo `examples/server_robustness.nim` on the host. **Three independent
signals agree:**

1. **On-device artifact** `ux0:data/netty_robustness.txt` (pulled off the card —
   also confirms Vita `writeFile` works):

   ```
   netty Vita robustness
   target=10.0.0.135:1999
   large.500=PASS parts~2
   large.1500=PASS parts~4
   large.4096=PASS parts~9
   pp.lockstep ok=300/300 lost=0 rttMs[min/avg/max]=4.5/8.2/24.5 endedBy=complete
   pp.pipe recv=500/500 dupes=0 gaps=0 mism=0 endedBy=complete
   timing wall=1.0s mono=1.0s monotonic=true (expect ~1.0s)
   idle.heartbeat survived18s=true
   idle.silentTimeoutS=10.0 (expect ~10)
   idle.reconnect=PASS
   OVERALL=PASS
   ```

2. **On-screen:** `OVERALL=PASS` (operator-observed).
3. **Host server log:** the Vita (`10.0.0.220:49471`) echoed **809 messages /
   11788 bytes / largest 4096** on the main connection plus a clean reconnect —
   **byte-for-byte identical** to a known-PASS desktop reference run, so no
   lost/dropped/duplicated messages.

What this exercised that the basic converse did not: multi-part fragmentation +
reassembly (the 4096 B message → 9 UDP parts), sustained throughput (300 lockstep
+ 500 pipelined, in-order, no dup/loss), flow control, clock-rate sanity (ACK/
resend/timeout clock advances at wall rate), and the idle/timeout/reconnect
lifecycle (survives 18 s under heartbeat, times out at ~10 s when silent,
reconnects cleanly). WiFi RTT 4.5/8.2/24.5 ms (min/avg/max) vs ~2/3/5 ms on the
desktop loopback reference, as expected.

The shared phase logic (`examples/robustness_phases.nim`) is identical across
desktop / 3DS / Vita; the Vita build added only a `napMs` branch
(`sceKernelDelayThread`). Validated on desktop first (`OVERALL=PASS`, host
`TOTAL msgs=809`) to isolate the hardware run to the Vita path. No changes to
`src/netty.nim` or `src/netty/vitanet.nim` were needed — the port handles load
as-is.

## Bar 2 — Vita3K emulator converse: **NOT CONFIRMED** (superseded by Bar 3)

The app was installed into Vita3K (`ux0:/app/NETY00001`) and booted
(`Vita3K -r NETY00001`), but no inbound packet reached the host server within the
observation window, and Vita3K's GUI/console state was not capturable from the
automation context. Vita3K's host-LAN `sceNet` bridging is the known-unproven
factor (§07), and it loads at the link base so it could not test `-Wl,-q` anyway.
Left inconclusive — **Bar 3 on real hardware is the stronger gate and passed**, so
Bar 2 is not on the critical path. Revisit only if an emulator-only CI signal is
wanted later.
