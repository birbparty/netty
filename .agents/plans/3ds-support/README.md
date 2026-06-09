# Plan: Nintendo 3DS support for netty

Add 3DS cross-compilation to netty and prove it by having a **3DS client converse
with a netty server running on this machine at a known LAN IP**.

## The one-line thesis

Everything except the **socket layer** is a solved copy-job from the existing
reference ports (configy, boxy, raylib-nim-multiplatform). All the real risk lives
in netty's use of Nim's `net`/`nativesockets` against libctru's SOC service — so
that risk is front-loaded into a **gating empirical spike** (§01), and everything
downstream is shaped by what the spike finds, not by assumption.

## Read in order

| Doc | What |
|---|---|
| [00-overview.md](00-overview.md) | Goal, validation criterion, what's solved vs new, confirmed toolchain facts, decisions, sequencing |
| [01-socket-layer-spike.md](01-socket-layer-spike.md) | **GATING.** Empirically compile+link netty vs libctru; enumerate breakage |
| [02-socinit-lifecycle.md](02-socinit-lifecycle.md) | `acInit`/`socInit` bring-up in `newReactor`; **direct `socket()` fd creation** (dodge `SOCK_CLOEXEC` + protocol-0); hand-rolled `ctru3ds.nim` FFI |
| [03-host-resolution.md](03-host-resolution.md) | Numeric `inet_aton` bypass of `getAddrInfo` on **bind** (line 470) and **send**; recv-side is a non-issue (netty matches by `connId`) |
| [04-cross-compile-config.md](04-cross-compile-config.md) | Root `nim.cfg` `@if ds3:` block + libc stubs (configy single-file style) |
| [05-build-script.md](05-build-script.md) | `scripts/build_3ds.sh` (graceful no-op → `nim c -d:ds3` → `3dsxtool`) |
| [06-verify-and-example.md](06-verify-and-example.md) | LAN-bound `server_lan.nim` + `client_3ds.nim` + `verify/ds3` gate |
| [07-testing-validation.md](07-testing-validation.md) | Two bars (link gate vs hardware converse); emulator/firewall honesty |
| [08-task-graph.md](08-task-graph.md) | `bd` task breakdown with the gating dependency order |

## Validation criterion (definition of done)

3DS `.3dsx` client `connect`s to this machine's LAN IP:1999, sends `"hi"`, and
shows `REPLY: you said:hi` on its top screen, **while** the server logs
`GOT: hi from <3ds-ip>`. Both directions = a converse. The link gate is CI-able;
the converse is **manual on real hardware** (Citra/Azahar don't emulate the SOC
service — §07).

## Confirmed before writing this plan (not assumed)

- devkitARM, `3dsxtool`, and libctru socket headers are present on this machine
  (`/opt/devkitpro/...`).
- libctru exposes `socInit(u32* ctx, u32 size)` / `socExit()`, BSD sockets via
  `sys/socket.h`, `getaddrinfo` + `AI_NUMERICHOST` and `inet_aton` via
  `netdb.h`/`arpa/inet.h`, and newlib `fcntl` `O_NONBLOCK`/`F_SETFL`.
- netty's only OS coupling is the socket calls at `src/netty.nim:463-473`,
  `rawSend` (190), `readParts` (278), plus `epochTime`/`getMonoTime` timing
  (the latter confirmed real in libctru `syscalls.c`).
- The 3 reference ports solved the build toolchain but **none used sockets** —
  hence the spike. Note the spike proves **compile + link only**; all socket
  *runtime* behaviour is hardware-gated (no SOC in the emulator).
- Reviewer-confirmed gotchas baked into §02/§03: Nim's `createNativeSocket` ORs in
  `SOCK_CLOEXEC` (undefined in libctru) and passes `IPPROTO_UDP` (SOCU wants `0`);
  `bindAddr` calls `getAddrInfo` at construction; both libdl **and** librt stubs
  are required.

## Scope

**3DS only.** Vita is intentionally out of scope (the unified-cfg pattern makes it
a natural follow-up, but this plan does not include it).
