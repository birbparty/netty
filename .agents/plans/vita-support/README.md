# Plan: Sony PlayStation Vita support for netty

Add PS Vita cross-compilation to netty and prove it by having a **Vita client
converse with a netty server running on this machine at a known LAN IP** — the
exact shape of the already-shipped 3DS work (`.agents/plans/3ds-support`), retargeted
to the VitaSDK / `sceNet` stack.

## The one-line thesis

Everything except the **socket layer** is a solved copy-job from the existing
reference ports (raylib-nim-multiplatform, inputty, configy) and from netty's own
3DS port. All the real risk lives in netty's use of Nim's `net`/`nativesockets`
against the Vita's `sceNet` service — so, exactly as for 3DS, that risk is
front-loaded into a **gating empirical spike** (§01) and everything downstream is
shaped by what the spike finds, not by assumption.

## How Vita differs from the 3DS port (the whole reason this is a separate plan)

| | 3DS (shipped) | Vita (this plan) |
|---|---|---|
| Toolchain | devkitARM + libctru | VitaSDK + `arm-vita-eabi-gcc` |
| Net service | `acInit` + `socInit` (SOC) | `sceSysmoduleLoadModule(NET)` + `sceNetInit(pool)` + `sceNetCtlInit` |
| Socket API | newlib BSD sockets *work* (libctru wires them) | **unproven** — likely direct `sceNet*` FFI (`SceNetSockaddrIn`) |
| Address struct | `struct sockaddr_in` | `SceNetSockaddrIn` — **different layout** (see §03) |
| Non-blocking | `fcntl(O_NONBLOCK)` (works) | `sceNetSetsockopt(SCE_NET_SO_NBIO)` (Path B) |
| Reloc flag | n/a | `-Wl,-q` **mandatory** or data-abort on hardware |
| Package | `3dsxtool` → `.3dsx` | `vita-elf-create`→`make-fself`→`mksfoex` → `.vpk` |
| libdl / librt | both stubbed empty | libdl **real** in SDK; librt **missing** → stub if `-lrt` fires |
| Emulator converse | impossible (Azahar has no SOC) | **maybe** possible (Vita3K has a net stack) — to confirm; hardware still the gold gate |

## Read in order

| Doc | What |
|---|---|
| [00-overview.md](00-overview.md) | Goal, validation criterion, what's solved vs new, confirmed toolchain facts, decisions, sequencing |
| [01-socket-layer-spike.md](01-socket-layer-spike.md) | **GATING.** Compile **and link** netty vs VitaSDK; the link step decides Path A (BSD compat) vs Path B (`sceNet` FFI) |
| [02-net-bringup-and-sockets.md](02-net-bringup-and-sockets.md) | `sysmodule`+`sceNetInit(pool)`+`sceNetCtlInit` bring-up in `newReactor` (**required for both paths**); socket-fd creation; hand-rolled `vitanet.nim` FFI |
| [03-host-resolution.md](03-host-resolution.md) | `SceNetSockaddrIn` numeric bind/send via `sceNetInetPton`+`sceNetHtons`; the **`sin_family`-is-one-byte** layout trap; recv-side is a non-issue (netty matches by `connId`) |
| [04-cross-compile-config.md](04-cross-compile-config.md) | `nim.cfg` `@if vita:` block, `-Wl,-q`, `-d:release` (**not** `--opt:none`), librt stub |
| [05-build-script.md](05-build-script.md) | `scripts/build_vita.sh` (graceful no-op → `nim c -d:vita` → `vita-elf-create`→`fself`→`sfo`→`.vpk`) |
| [06-verify-and-example.md](06-verify-and-example.md) | Reuse `examples/server_lan.nim` + new `examples/client_vita.nim` (`psvDebugScreen`) + `verify/vita` gate |
| [07-testing-validation.md](07-testing-validation.md) | Three bars (link gate / Vita3K / physical hardware); `-Wl,-q` reloc honesty; FTP hot-swap workflow |
| [08-task-graph.md](08-task-graph.md) | `bd` task breakdown with the gating dependency order |

## Validation criterion (definition of done)

A Vita `.vpk` client `connect`s to this machine's LAN IP:1999, sends `"hi"`, and
shows `REPLY: you said:hi` on screen (via `psvDebugScreen`), **while** the server
logs `GOT: hi from <vita-ip>`. Both directions = a converse. The link gate is
CI-able; the converse runs on **Vita3K** as a pre-check and on a **physical PS
Vita** as the gold gate.

## Confirmed before writing this plan (not assumed)

- VitaSDK is installed on this machine: `/usr/local/vitasdk`,
  `arm-vita-eabi-gcc` **15.2.0**, `vita-elf-create`/`vita-make-fself`/`vita-mksfoex`
  on `$VITASDK/bin` (per raylib-nim-multiplatform `scripts/build_vita.sh`).
- The Vita net service surface exists in the SDK headers:
  - `psp2/sysmodule.h` → `SCE_SYSMODULE_NET = 0x0001`,
    `sceSysmoduleLoadModule`/`sceSysmoduleUnloadModule`.
  - `psp2/net/net.h` → `sceNetInit(SceNetInitParam*)`/`sceNetTerm`,
    `sceNetSocket`/`sceNetBind`/`sceNetSendto`/`sceNetRecvfrom`/`sceNetSetsockopt`/
    `sceNetSocketClose`, `sceNetInetPton`, `sceNetHtons`.
  - `psp2/net/netctl.h` → `sceNetCtlInit`/`sceNetCtlTerm`/`sceNetCtlInetGetState`,
    `SCE_NETCTL_STATE_CONNECTED`.
  - `psp2common/net.h` → `SceNetInitParam{void* memory; int size; int flags}`,
    `SceNetSockaddrIn{u8 sin_len; u8 sin_family; u16 sin_port; SceNetInAddr sin_addr;
    u16 sin_vport; char sin_zero[6]}`, `SCE_NET_AF_INET=2`, `SCE_NET_SOCK_DGRAM=2`,
    `SCE_NET_IPPROTO_UDP=17`, `SCE_NET_SOL_SOCKET=0xFFFF`, `SCE_NET_SO_NBIO=0x1100`.
  - The newlib BSD headers (`sys/socket.h`, `netinet/in.h`, `arpa/inet.h`,
    `netdb.h`, `sys/select.h`) are *also* present plus a `psp2/net/net_syscalls.h`
    compat layer — hence Path A is worth a spike, but is **not** the leaning (§01).
- `libdl.a` is **present** in the SDK (`arm-vita-eabi/lib/libdl.a`); `librt.a` is
  **absent** — opposite of the 3DS situation (which stubs both).
- netty's only OS coupling is the same socket sites the 3DS port already branches:
  `src/netty.nim` `newReactor` (≈479–530), `rawSend` (≈454), `sendMagic` (≈199),
  `readParts`/`recvFrom` (≈284), plus `epochTime`/`getMonoTime` timing.
- The reference ports solved the VitaSDK **build toolchain** (`-Wl,-q`, libc-before-Sce
  link order, `.vpk` packaging, Vita3K-hides-reloc-bugs) but **none used sockets** —
  so the socket behaviour is the one thing we prove empirically, not copy.

## Scope

**Vita only.** This plan does not touch the shipped 3DS path except to add parallel
`when defined(vita)` branches alongside the existing `when defined(ds3)` ones at the
same socket sites. PSP is out of scope (noted only as a future "extract a console
socket interface" refactor if a third console lands — do **not** do that now).
