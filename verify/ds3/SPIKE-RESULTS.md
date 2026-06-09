# §01 socket-layer spike — results

Ran `scripts/build_3ds.sh verify/ds3/spike.nim` on a host with devkitARM +
libctru present (`/opt/devkitpro`). Goal: prove netty's source + 3DS socket FFI
**compile and link** (Bar 1). Runtime behaviour is still hardware-only (Bar 2,
no SOC in emulators).

**Outcome: PASS.** Both `verify/ds3/spike.nim` and `examples/client_3ds.nim`
cross-compile, link, and package to valid `.3dsx`
(`file` → "Nintendo 3DS Homebrew Application (3DSX)"). Desktop `nimble test`
stays green throughout.

## Symbols that broke and how each was resolved

The spike surfaced four distinct breakages. Two were anticipated by the plan;
**two were new discoveries** (the IPv6 struct and AF_UNIX), both compile-time.

| # | Breakage | Resolution | Where |
|---|---|---|---|
| 1 | `SOCK_CLOEXEC` undefined (Nim `createNativeSocket` ORs it in) | Create the fd via direct libctru `socket(AF_INET,SOCK_DGRAM,0)` (`ctruUdpSocket`) and wrap with `newSocket(fd,...)`; `createNativeSocket` is then never referenced/emitted | `src/netty/ctru3ds.nim`, `newReactor` |
| 2 | `IPPROTO_UDP` (17) rejected by SOCU (runtime) | Same fix — protocol `0` in `ctruUdpSocket` | `src/netty/ctru3ds.nim` |
| 3 | **NEW:** `struct sockaddr_in6` incomplete type — libctru has no IPv6, but Nim's `net.recvFrom` and `nativesockets.getLocalAddr` declare it | Bypass both on ds3: raw `recvFrom3ds` (recvfrom + `inet_ntoa`/`ntohs`) and `localPort3ds` (getsockname). Unreferenced, the offending Nim procs aren't emitted | `recvFrom3ds`/`localPort3ds`; `readParts`, `newReactor` |
| 4 | **NEW:** `AF_UNIX` undeclared in `nativesockets` module init | `--passC:"-DAF_UNIX=1"` — symbol only needs to exist; netty never uses Unix sockets | `nim.cfg` `@if ds3` |

`getaddrinfo` never appears in the link — it is fully bypassed: `bindAny3ds`
(raw `bind`, INADDR_ANY) replaces `bindAddr`, and `rawSend3ds` (raw `sendto` +
`inet_aton`) replaces `sendTo`, in both `rawSend` and `sendMagic`.

## Confirmed against headers / behaviour

- `socInit(u32*, u32)` / `socExit()`; `memalign(0x1000, 0x100000)` buffer, never
  freed (`soc.h`, official `network/sockets` example).
- `struct sockaddr_in`: `sin_family`/`sin_port` u16, `sin_addr.s_addr` u32, no
  `sin_len` (`netinet/in.h`). Imported as the real C structs for correct ABI.
- `AF_INET == PF_INET == 2`, `SOCK_DGRAM == 2`, `AF_INET6 == 23` (defined; the
  *struct* `sockaddr_in6` is not — that's breakage #3).
- AC service: `acInit`/`acExit`/`acWaitInternetConnection`/`ACU_GetWifiStatus`
  (`services/ac.h`).
- `setBlocking(false)` → `fcntl(F_SETFL,O_NONBLOCK)` links cleanly (no shim).
- Stub libs: **both** `libdl.a` and `librt.a` required (linker pulls `-ldl` and
  `-lrt`); empty archives satisfy them, real `clock_*` come from libctru.

## Link command of record

`nim c -d:ds3 -d:release --opt:none`, toolchain + `-lctru -lm` from
`nim.cfg`'s `@if ds3` block, with empty `libdl.a`/`librt.a` on `-L.`. No extra
libraries beyond `-lctru -lm` were needed.

## Not yet verified (Bar 2 — needs hardware)

Whether `socInit`/`acInit` succeed, sockets actually move bytes, `inet_aton`
send reaches the host, the reply is matched (by connId), and the clock advances —
all require a real 3DS on the LAN. See `07-testing-validation.md` and the
procedure in `verify/ds3/README.md`.
