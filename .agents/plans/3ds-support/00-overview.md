# Add Nintendo 3DS support to netty — Overview

## Goal

Make netty (a reliable-UDP library for games, `src/netty.nim`) cross-compile for
the Nintendo 3DS and run as a **client** that converses with a netty **server**
running on this machine at a known LAN IP.

## Definition of done (the validation criterion)

A 3DS client (`.3dsx` running on hardware) `connect`s to this machine's LAN IP
on a UDP port, `send`s a message, and receives the server's reply — i.e. a full
netty round-trip over real WiFi. Concretely:

1. This machine runs a netty server **bound to its LAN IP / `0.0.0.0`** (not
   `127.0.0.1` — a 3DS on WiFi cannot reach loopback).
2. The 3DS runs a netty client that `connect`s to that IP:port, sends `"hi"`,
   and prints the server's `"you said:hi"` reply on the top screen.
3. Both directions verified: server logs the inbound message; 3DS shows the reply.

The CI-able part of this is the **compile + link gate** (§01). The converse
itself is **manual-on-hardware** (§07) — see the honesty note there.

## What's already solved vs. what's actually new

netty's reliability protocol (fragmentation, sequencing, ACK/resend, timeouts in
`src/netty.nim`) is pure Nim and platform-agnostic. The **entire** porting risk
lives in one place: the socket layer.

netty's only OS coupling (from `src/netty.nim`):
- `import ... nativesockets, net, ... std/monotimes, times, os` (line 1–2)
- `newSocket(AF_INET, SOCK_DGRAM, IPPROTO_UDP, buffered=false)` (line 463–468)
  — ⚠ routes through Nim's `createNativeSocket`, which (a) ORs in `SOCK_CLOEXEC`
  (undefined in libctru → **compile error**) and (b) passes `IPPROTO_UDP` (17),
  which SOCU rejects — it wants protocol `0`. See §02 (create the fd via direct
  libctru `socket()` FFI instead).
- `socket.getFd().setBlocking(false)` (line 469) — `fcntl(F_SETFL,O_NONBLOCK)`;
  **confirmed OK** (matches the official devkitPro socket example).
- `socket.bindAddr(port, host)` + `getLocalAddr()` (line 470–473) — ⚠ Nim's
  `bindAddr` **always** calls `getAddrInfo` (even for `""`/`"0.0.0.0"`), so the
  buggy libctru resolver runs at *construction*, before any packet. See §03.
- `socket.sendTo(host, port, packet)` (rawSend, line 196) — Nim's `sendTo` calls
  `getAddrInfo` on **every** send → numeric bypass in §03.
- `socket.recvFrom(buf, len, host, port)` (readParts, line 278) — fine; netty
  matches inbound packets by `connId` (`getConn`, line 119/313), **not** by the
  source-address string, so recv-side host formatting is a non-issue.
- `epochTime()` / `getMonoTime().ticks` for timing & RNG seed (line 394, 458) —
  **confirmed implemented** in libctru `syscalls.c` (`osGetTime`,
  `svcGetSystemTick`); hardware-confirm-only, not a port risk.

Most of that works against libctru's newlib BSD-socket surface, but **three
items need real `when defined(ds3)` branches, not just a shim**: socket-fd
creation (SOCK_CLOEXEC + protocol 0, §02), the constructor-time `bindAddr`
resolver (§03), and per-send `getAddrInfo` (§03). The reference ports (boxy,
configy, raylib-nim-multiplatform) solved the **build toolchain** but **none of
them used sockets** — so the socket behaviour is the one thing we must prove
empirically, not copy.

## Toolchain facts confirmed on this machine

- `/opt/devkitpro/devkitARM/bin` exists (devkitARM present).
- `/opt/devkitpro/tools/bin/3dsxtool` exists.
- libctru socket headers present:
  - `/opt/devkitpro/libctru/include/3ds/services/soc.h` →
    `Result socInit(u32 *context_addr, u32 context_size);` and `socExit(void)`.
  - `/opt/devkitpro/libctru/include/sys/socket.h`, `netinet/in.h`,
    `arpa/inet.h` (`inet_addr`, `inet_aton`), `netdb.h`
    (`getaddrinfo`, `AI_NUMERICHOST 0x04`, `gethostbyname`).
- newlib `fcntl` defines `O_NONBLOCK`, `F_GETFL`, `F_SETFL` — so Nim's
  posix `setBlocking(false)` path (fcntl) should be honoured by libctru sockets.

These lower the risk on non-blocking I/O and timing, but do not remove the
host-resolution risk — libctru's `getaddrinfo` is historically incomplete and
(confirmed in `soc_getaddrinfo.c`) issues an SOC IPC round-trip even for numeric
hosts, so we design a numeric bypass (§03) rather than assume it.

> **What the §01 spike actually proves.** This dev machine has no SOC emulation
> (Citra/Azahar don't emulate `soc:` — §07), so the spike can only verify
> **compile + link**. Whether `socInit` succeeds, whether `socket()` accepts the
> protocol arg, whether `getaddrinfo` works on a numeric host, and whether the
> clock advances are all **runtime** facts only provable on hardware (§07 Bar 2).
> Don't let a green spike imply the network works — it proves the build, not the
> sockets.

## Key design decisions (resolve in the named docs)

| Decision | Where | Leaning |
|---|---|---|
| Treat 3DS as `--os:linux --cpu:arm` + `-d:ds3` (the established pattern) | §04 | Yes — matches all 3 ref repos |
| Does `newReactor` own `socInit`/`socExit` (+ `acInit`) under `when defined(ds3)`? | §02 | Yes — networking bring-up belongs in the reactor |
| **Create the socket fd via direct libctru `socket(AF_INET,SOCK_DGRAM,0)` FFI** (bypass Nim's `createNativeSocket`) to dodge `SOCK_CLOEXEC` + `IPPROTO_UDP` | §02 | Yes — required for both the compile error and the SOCU protocol rejection |
| Host resolution: bypass `getaddrinfo` with `inet_aton` + raw `bind`/`sendto` | §03 | Numeric path as a `when defined(ds3)` branch on **bind** and **send** |
| Network bring-up: `acInit`+`ACU_GetWifiStatus` before `socInit`, or rely on Homebrew-Launcher AC session? | §02 | Add `acInit`+status poll; document launcher dependency as the fallback |
| FFI: hand-rolled minimal `ctru` shim vs. a nimble package | §02 | Hand-rolled `{.importc, header: "<3ds.h>".}` — matches configy `verify/ds3/ctru.nim` |
| Vita too? | — | **No.** Scope is 3DS only. Mention Vita as future-parallel at most. |

## Sequencing (each step gates the next)

1. **§01 Socket-layer spike (GATING).** Attempt to compile+link netty for 3DS
   against libctru and enumerate exactly what breaks. Everything downstream is
   *determined by* this output — do it first, empirically.
2. **§02 Network bring-up + socket-fd creation + ctru FFI shim.** `acInit`/`socInit`
   teardown, and direct `socket()` fd creation under `when defined(ds3)`.
3. **§03 Host-resolution bypass.** Numeric `inet_aton` path on bind + send.
4. **§04 Cross-compile config + libc stubs.** `nim.cfg` `@if ds3` block, libdl/librt stubs.
5. **§05 Build script.** `scripts/build_3ds.sh` (configy's minimal, graceful-no-op style).
6. **§06 Verify gate + example.** 3DS client `.3dsx` + LAN-bound server example.
7. **§07 Testing & validation honesty.** Emulator caveats, hardware-on-LAN, firewall.
8. **§08 Task graph.** Beads breakdown.

## Files this plan will add/touch (preview)

- `nim.cfg` (new, repo root) — `@if ds3:` block, `--path:"src"` for LSP.
- `scripts/build_3ds.sh` (new).
- `src/netty.nim` (touch) — `when defined(ds3)` blocks for socInit + host resolution.
- `src/netty/ctru3ds.nim` (new) — minimal libctru FFI (soc + apt/gfx for the example).
- `examples/server_lan.nim` (new) — server bound to LAN IP/`0.0.0.0`.
- `examples/client_3ds.nim` (new) — 3DS client exerciser.
- `verify/ds3/` (new) — compile/link gate + README.
- `netty.nimble` (maybe touch) — only if a `task`/binDir entry helps; otherwise untouched.
