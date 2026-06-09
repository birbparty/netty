# §01 Vita socket-layer spike — RESULTS

Run: 2026-06-08, `arm-vita-eabi-gcc 15.2.0`, VitaSDK `/usr/local/vitasdk`,
Nim 2.2.10. Compile + link only (runtime is hardware/Vita3K-gated, §07).

## Verdict: **Path B — direct `sceNet` FFI** (`src/netty/vitanet.nim`)

| Probe | Result |
|---|---|
| **Path B** — `verify/vita/spike_scenet.nim` (sceNet FFI) | **compiles, links, and `vita-elf-create` succeeds** (396 KB `.velf`). All of `sceSysmoduleLoadModule`, `sceNetInit`, `sceNetCtlInit`, `sceNetSocket`, `sceNetSetsockopt(SO_NBIO)`, `sceNetBind`, `sceNetSendto`, `sceNetRecvfrom`, `sceNetInetPton`, `sceNetHtons`, `SceNetSockaddrIn` ABI resolve against the provisional stub set. |
| **Path A** — `verify/vita/spike_bsd.nim` (`import netty`, desktop path under `-d:vita`) | **fails at COMPILE.** `nativesockets.nim`'s `createNativeSocket` references `SOCK_CLOEXEC`, and `toInt` references `IPPROTO_RAW` / `IPPROTO_ICMPV6` — **none defined in VitaSDK's newlib headers**. (3DS hit only `SOCK_CLOEXEC`; Vita adds two more.) |
| **BSD link probe** (raw `socket`/`bind`/`sendto`/`recvfrom`/`getaddrinfo` via direct `importc`, bypassing `createNativeSocket`) | **links cleanly.** So the newlib BSD *symbols* exist on VitaSDK — Path A's blocker is purely the `createNativeSocket` compile surface, not missing link symbols. |

**Why Path B despite BSD symbols linking:** the BSD wrappers still sit on top of
`sceNetInit` (no bring-up saved), `getaddrinfo`/`fcntl`-nonblocking runtime
behaviour on Vita is the historically-incomplete surface the plan flagged, and
Path B is the homebrew-scene standard. Path B is self-contained, already proven to
package, and mirrors the shipped `src/netty/ctru3ds.nim` 1:1 — making each
`src/netty.nim` socket site a clean 3-way `when ds3 / vita / else`. Decision is
unambiguous.

## Required compile fixup (the Vita analogue of 3DS's `-DAF_UNIX=1`)

netty `import`s `nativesockets, net` unconditionally (line 1), so `nativesockets.nim`
**compiles even on Path B**, and its `SOCK_CLOEXEC` / `IPPROTO_RAW` / `IPPROTO_ICMPV6`
references must be satisfied for codegen. Add to the `@if vita:` block (§04):

```
--passC:"-DSOCK_CLOEXEC=0 -DIPPROTO_RAW=255 -DIPPROTO_ICMPV6=58"
```

(Standard POSIX values; `SOCK_CLOEXEC=0` makes Nim's `& ~SOCK_CLOEXEC` a harmless
no-op — netty creates the fd via `sceNetSocket` anyway, never `createNativeSocket`.)
Whether all three are reachable after dead-code elimination once `vitanet`'s
branches replace the socket sites is confirmed during §02/§03 implementation; keep
the define set minimal to what the netty build actually pulls.

## Authoritative `--passL` stub set (FINAL — confirmed by linking netty core)

netty core (`import netty`, `-d:vita`) links + packages to a `.velf` with:
`-Wl,--start-group -lc -lm -lpthread -lSceNet_stub -lSceNetCtl_stub
-lSceSysmodule_stub -lSceLibKernel_stub -lSceKernelThreadMgr_stub -Wl,--end-group`
plus the mandatory `-Wl,-q` and an empty `librt.a` on `-L.`. This is the set now
in `nim.cfg`'s `@if vita:` block. The example adds display/ctrl/io stubs via its
own `examples/client_vita.nim.cfg` (`-lSceDisplay_stub -lSceCtrl_stub
-lSceProcessmgr_stub -lSceSysmem_stub`), keeping core headless.

## Stub facts confirmed (FINAL, by linking netty)

- `libdl.a` **present** in the SDK → `-ldl` (Nim injects it for `--os:linux`)
  resolves; **no libdl stub needed** (opposite of 3DS). Confirmed: netty links
  with bare `-ldl`, no stub.
- `librt.a` **absent** and **`-lrt` DOES fire** — netty's full build pulls
  `std/os`→`times`. An empty `librt.a` (created by `scripts/build_vita.sh` on
  `-L.`) satisfies it. Must stay empty so it doesn't shadow the real
  `clock_gettime` (runtime-gated, §07).
- `-lpthread` **required**: `std/exitprocs` (netty's `addExitProc` teardown hook)
  references `pthread_mutex_lock/unlock/init`, even under `--threads:off`. VitaSDK
  ships a real `libpthread.a`; added to the link group.
- `-Wl,-q` honoured end-to-end: `vita-elf-create` consumed both the Path B probe
  `.velf` (396 KB) and the full netty client `.velf` (→ `client_vita.vpk`) with no
  relocation complaint.

## Runtime still unproven (do not overclaim)

Whether `sceNetInit` succeeds on a 1 MiB pool, whether `sceNetSocket` returns a
usable fd, whether `sceNetRecvfrom` returns negative on no-data the way
`readParts` expects, and whether `epochTime()`/`getMonoTime()` advance are all
**runtime** facts — proven only on Vita3K/hardware (§07). This spike proves the
**build**, not the network.
