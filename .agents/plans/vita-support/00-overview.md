# Add Sony PS Vita support to netty — Overview

## Goal

Make netty (a reliable-UDP library for games, `src/netty.nim`) cross-compile for
the Sony PlayStation Vita and run as a **client** that converses with a netty
**server** running on this machine at a known LAN IP — the same definition of
done as the shipped 3DS port, retargeted to the VitaSDK / `sceNet` stack.

## Definition of done (the validation criterion)

A Vita client (`.vpk` running on Vita3K and on hardware) `connect`s to this
machine's LAN IP on a UDP port, `send`s a message, and receives the server's
reply — a full netty round-trip over real WiFi. Concretely:

1. This machine runs a netty server **bound to its LAN IP / `0.0.0.0`** (not
   `127.0.0.1` — a Vita on WiFi cannot reach loopback). Reuse the existing
   `examples/server_lan.nim` from the 3DS work unchanged.
2. The Vita runs a netty client that `connect`s to that IP:port, sends `"hi"`,
   and prints the server's `"you said:hi"` reply on screen (`psvDebugScreen`).
3. Both directions verified: server logs the inbound message; Vita shows the reply.

The CI-able part is the **compile + link gate** (§01). The converse runs on
**Vita3K** as a pre-check and on a **physical PS Vita** as the gold gate (§07).

## What's already solved vs. what's actually new

netty's reliability protocol (fragmentation, sequencing, ACK/resend, timeouts in
`src/netty.nim`) is pure Nim and platform-agnostic. The **entire** porting risk
lives in one place: the socket layer. Two distinct bodies of prior art cover
everything else:

- **The VitaSDK build toolchain** is solved by raylib-nim-multiplatform
  (`nim_vita.cfg`, `scripts/build_vita.sh`, `config.nims`) and the
  `.agents/docs/vita-debugging/README.md` journal: `-Wl,-q` is mandatory, libc
  must precede the `Sce*_stub`s in link order, `.vpk` packaging is
  `vita-elf-create`→`make-fself`→`mksfoex`→zip, and **Vita3K loads at the link
  base so it hides relocation bugs** — always finish on hardware.
- **The Nim-library-to-Vita port shape** is solved by inputty's
  `.agents/plans/vita-support/` (concept gate, per-example `.cfg`, `psvDebugScreen`
  vendored from the SDK samples, the three-tier verification asymmetry).

netty's OS coupling (from `src/netty.nim`), and the Vita disposition of each:

- `import ... nativesockets, net, ... std/monotimes, times, os` (line 1–2) — these
  must still *compile* under VitaSDK. Whether they also *link and run* is the §01
  question. On 3DS, `nativesockets`' init referenced `AF_UNIX` (absent in libctru)
  and was patched with `-DAF_UNIX=1`; expect an analogous compile-surface fixup
  here, to be enumerated by the spike, not guessed.
- `newSocket(AF_INET, SOCK_DGRAM, IPPROTO_UDP, buffered=false)` (≈495) — on 3DS
  this routed through Nim's `createNativeSocket` and was replaced by a direct
  libctru `socket()` FFI. On Vita the analogous replacement is `sceNetSocket`
  (§02), **if** the spike shows the BSD path doesn't link/run.
- `socket.getFd().setBlocking(false)` (≈509) — `fcntl(O_NONBLOCK)`. Under the
  `sceNet` API the equivalent is `sceNetSetsockopt(fd, SOL_SOCKET, SO_NBIO, 1)`
  (§02). Whether the newlib `fcntl` path reaches `sceNet` is a spike item.
- `socket.bindAddr(port, host)` + `getLocalAddr()` (≈518/525) — Nim's `bindAddr`
  always calls `getAddrInfo`. `sceNet` has **no** `getaddrinfo`; you build a
  `SceNetSockaddrIn` directly via `sceNetInetPton`/`sceNetHtons` (§03). The same
  numeric-only constraint as 3DS — and exactly netty's use (a known LAN IP, no DNS).
- `socket.sendTo(host, port, packet)` (rawSend, ≈454; sendMagic, ≈199) — replaced
  by `sceNetSendto` against a numeric `SceNetSockaddrIn` (§03).
- `socket.recvFrom(buf, len, host, port)` (readParts, ≈284) — replaced by
  `sceNetRecvfrom`; recv-side host formatting is a non-issue because netty matches
  inbound packets by `connId` (`getConn`), **not** by the source-address string —
  identical to the 3DS analysis.
- `epochTime()` / `getMonoTime().ticks` for timing & RNG seed — **runtime-gated
  risk carried over from 3DS.** netty's reliability (ackTime 0.25s, connTimeout
  10s) depends on these advancing. On 3DS libctru was confirmed to implement
  `gettimeofday`/`clock_gettime` for real; on Vita+newlib this is **unconfirmed**.
  Confirm advancing `reactor.time` on hardware, and ensure the librt stub (§04)
  only satisfies the injected `-lrt` and does **not** shadow a real `clock_gettime`.

> **The reference ports solved the build, not the sockets.** raylib-nim-multiplatform
> and inputty proved VitaSDK cross-compilation and `.vpk` packaging, but **none of
> them opened a socket.** So the socket behaviour — does the BSD layer link, does
> `sceNetInit` succeed, does `sceNetRecvfrom` return EWOULDBLOCK-style negatives,
> does the clock advance — must be proven empirically (§01 + §07), not copied.

## Path A vs Path B (the central decision the spike resolves)

| | Path A — newlib BSD compat | Path B — direct `sceNet` FFI |
|---|---|---|
| What | Nim's `net`/`nativesockets` Just Works (like desktop), plus net bring-up | Hand-rolled `vitanet.nim` shim: `sceNetSocket`/`Bind`/`Sendto`/`Recvfrom` |
| Analogy | desktop netty + an init call | `ctru3ds.nim`, retargeted |
| Cost | small `when defined(vita)` surface | a new `src/netty/vitanet.nim`, parallel to `ctru3ds.nim` |
| Likelihood | **lower** — Vita's newlib BSD layer is historically incomplete and still sits on top of `sceNetInit` | **higher** — this is the homebrew-scene standard |

**Realistic leaning: Path B**, mirroring `ctru3ds.nim`. The spike's **link** step
(not its compile step) is the A/B discriminator: the BSD symbols may compile and
still fail to link (or link and silently move no bytes at runtime). Net bring-up
(§02) is required **either way** — the BSD layer does not auto-init `sceNet`.

## Toolchain facts confirmed on this machine

- VitaSDK at `/usr/local/vitasdk`; `arm-vita-eabi-gcc 15.2.0`; `vita-elf-create`,
  `vita-make-fself`, `vita-mksfoex` present (raylib-nim-multiplatform builds with them).
- `psp2/sysmodule.h`: `SCE_SYSMODULE_NET = 0x0001`, `sceSysmoduleLoadModule(id)`,
  `sceSysmoduleUnloadModule(id)`.
- `psp2/net/net.h`: `sceNetInit(SceNetInitParam*)`, `sceNetTerm()`,
  `sceNetSocket(name,domain,type,protocol)`, `sceNetBind`, `sceNetSendto`,
  `sceNetRecvfrom`, `sceNetSetsockopt`, `sceNetSocketClose`, `sceNetInetPton`,
  `sceNetHtons`.
- `psp2/net/netctl.h`: `sceNetCtlInit()`, `sceNetCtlTerm()`,
  `sceNetCtlInetGetState(int*)`, `SCE_NETCTL_STATE_CONNECTED`.
- `psp2common/net.h`: `SceNetInitParam{void* memory; int size; int flags}` (size
  asserted `0xC`); **`SceNetSockaddrIn{u8 sin_len; u8 sin_family; u16 sin_port;
  SceNetInAddr sin_addr; u16 sin_vport; char sin_zero[6]}`** (note the 1-byte
  family and the `sin_vport` — *not* BSD layout, see §03); `SCE_NET_AF_INET=2`,
  `SCE_NET_SOCK_DGRAM=2`, `SCE_NET_IPPROTO_UDP=17`, `SCE_NET_SOL_SOCKET=0xFFFF`,
  `SCE_NET_SO_NBIO=0x1100`.
- BSD headers (`sys/socket.h`, `netinet/in.h`, `arpa/inet.h`, `netdb.h`,
  `sys/select.h`) + `psp2/net/net_syscalls.h` compat layer are present (Path A bait).
- `libdl.a` present in the SDK; `librt.a` absent.

## Key design decisions (resolve in the named docs)

| Decision | Where | Leaning |
|---|---|---|
| Treat Vita as `--cpu:arm --os:linux` + `-d:vita` (the established pattern) | §04 | Yes — matches raylib-nim-multiplatform / inputty |
| Socket path: BSD compat (A) vs direct `sceNet` FFI (B) | §01 | **B** (the spike's *link* step decides) |
| `newReactor` owns net bring-up under `when defined(vita)` | §02 | Yes — networking bring-up belongs in the reactor, exactly as `ensureSoc()` for 3DS |
| Bring-up = `sysmodule(NET)` → `sceNetInit(malloc pool, ~1 MiB)` → `sceNetCtlInit` (+ bounded `InetGetState` poll) | §02 | Yes; **required for both A and B** |
| Hand-rolled `src/netty/vitanet.nim` FFI (mirror `ctru3ds.nim`), no nimble pkg | §02 | Yes — every reference repo hand-rolls |
| Address struct: **importc `SceNetSockaddrIn` by name** (do NOT reuse ctru3ds's `SockAddrIn`) | §03 | Yes — layout differs (1-byte family, `sin_vport`) |
| Non-blocking via `sceNetSetsockopt(SO_NBIO,1)` (Path B) | §02 | Yes |
| `-Wl,-q` in the cfg | §04 | **Mandatory** — non-negotiable per the vita-debugging journal |
| Build opt level: `-d:release` (NOT 3DS's `--opt:none`) | §04/§05 | `-d:release` — the `--opt:none` was a devkitARM miscompile workaround, irrelevant here |
| librt stub only if `-lrt` fires at link | §04 | Conditional; libdl needs **no** stub (SDK ships it) |
| Example on-screen output | §06 | `psvDebugScreen` vendored from `$VITASDK/share/.../samples/common/` (inputty recipe) |
| PSP / a shared console-socket interface | — | **No.** Vita only. Note the refactor as future-if-PSP-lands. |

## Sequencing (each step gates the next)

1. **§01 Socket-layer spike (GATING).** Compile **and link** netty for Vita against
   VitaSDK and enumerate exactly what breaks. The link result picks Path A or B.
   Everything downstream is *determined by* this output — do it first, empirically.
2. **§02 Net bring-up + socket creation + `vitanet.nim` FFI.** `sysmodule`+`sceNetInit`+
   `sceNetCtlInit` teardown, socket fd via `sceNetSocket`, `SO_NBIO` non-blocking.
3. **§03 Host-resolution / address build.** Numeric `SceNetSockaddrIn` on bind + send.
4. **§04 Cross-compile config.** `nim.cfg` `@if vita:` block, `-Wl,-q`, librt stub.
5. **§05 Build script.** `scripts/build_vita.sh` (graceful no-op → `nim c -d:vita` → `.vpk`).
6. **§06 Verify gate + example.** Vita client `.vpk` + reuse the LAN-bound server.
7. **§07 Testing & validation honesty.** Link gate vs Vita3K vs physical hardware; FTP.
8. **§08 Task graph.** Beads breakdown.

## Files this plan will add/touch (preview)

- `nim.cfg` (touch, repo root) — add an `@if vita:` block beside the existing `@if ds3:`.
- `scripts/build_vita.sh` (new).
- `src/netty.nim` (touch) — add `when defined(vita)` branches beside the existing
  `when defined(ds3)` ones at each socket site (3-way `when` with the desktop `else`).
- `src/netty/vitanet.nim` (new) — minimal `sceNet`/`sceNetCtl`/`sysmodule` FFI
  (Path B), parallel to `src/netty/ctru3ds.nim`.
- `examples/client_vita.nim` (new) — Vita client exerciser (`psvDebugScreen` shell).
- `examples/vita_debugscreen.c` + vendored `debugScreen.*` (new) — on-screen text.
- `examples/server_lan.nim` (reuse, unchanged) — server bound to LAN IP/`0.0.0.0`.
- `verify/vita/` (new) — compile/link spike + README, mirroring `verify/ds3/`.
- `.gitignore` (touch) — Vita build artifacts (`*.velf`, `eboot.bin`, `param.sfo`,
  `*.vpk`, a reserved `librt.a` stub line).
