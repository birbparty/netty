# §02 — Net bring-up lifecycle + socket creation + `vitanet.nim` FFI

On Vita, **every** socket call fails until the net stack is brought up:
`sceSysmoduleLoadModule(SCE_SYSMODULE_NET)` → `sceNetInit(pool)` → `sceNetCtlInit`.
netty's reliability loop makes socket calls deep inside `rawSend`/`readParts`, so —
exactly as `ensureSoc()` does for 3DS — the init must happen **before the first
`newReactor` socket is created**, and teardown on process exit.

> **Required for both Path A and Path B.** Even if the spike (§01) shows the newlib
> BSD layer links, those wrappers sit *on top of* `sceNetInit`. Bring-up is not a
> Path-B-only concern. The only thing the path choice changes is the socket-call
> surface below the bring-up.

## The `sceNet` contract (confirmed from headers)

From `psp2/sysmodule.h`, `psp2/net/net.h`, `psp2/net/netctl.h`, `psp2common/net.h`:

```c
int  sceSysmoduleLoadModule(SceSysmoduleModuleId id);   // SCE_SYSMODULE_NET = 0x0001
int  sceSysmoduleUnloadModule(SceSysmoduleModuleId id);

typedef struct SceNetInitParam { void *memory; int size; int flags; } SceNetInitParam; // sizeof == 0xC
int  sceNetInit(SceNetInitParam *param);
int  sceNetTerm(void);

int  sceNetCtlInit(void);
void sceNetCtlTerm(void);
int  sceNetCtlInetGetState(int *state);   // SCE_NETCTL_STATE_CONNECTED == 3

int  sceNetSocket(const char *name, int domain, int type, int protocol);
int  sceNetSetsockopt(int s, int level, int optname, const void *optval, unsigned int optlen);
int  sceNetSocketClose(int s);
```

Requirements (Vita convention, well-established in homebrew):

- `sceNetInit` needs a caller-owned **memory pool**: `malloc` ~`0x100000` (1 MiB),
  pass it as `SceNetInitParam.memory` with `.size` and `.flags = 0`. The pool must
  **stay alive** for the lifetime of socket use (don't free before `sceNetTerm`).
- The NET sysmodule must be loaded **before** `sceNetInit`.
- `sceNetCtlInit` is needed to query link state (`sceNetCtlInetGetState`); bring it
  up after `sceNetInit`.
- All four init calls return `0` on success (or `< 0` SCE error). Check them.

## Decision: the reactor owns net bring-up (mirror `ensureSoc`)

netty is the networking layer, so net bring-up belongs in the reactor — Vita users
get working sockets from a plain `newReactor`, no boilerplate. Design mirrors the
shipped 3DS `ensureSoc()` (`src/netty/ctru3ds.nim:111`):

- A module-level `var netInited = false` guard so init runs **once** across many
  reactors (netty supports many reactors per process). Vita is `--threads:off`, so
  a plain global suffices (no threadvar) — same as 3DS.
- Init lazily inside `newReactor(address: Address)` under `when defined(vita)`,
  **before** the socket fd is created, via an `ensureNet()` call symmetric to
  `ensureSoc()`.
- **Link-state poll, bounded and best-effort.** After `sceNetCtlInit`, poll
  `sceNetCtlInetGetState` until `SCE_NETCTL_STATE_CONNECTED` with a timeout (~5 s,
  `sceKernelDelayThread`), then proceed best-effort — analogous to the 3DS
  `ACU_GetWifiStatus` poll that deliberately avoids `acWaitInternetConnection`
  (which would block forever on an isolated test LAN). On Vita3K and on a Vita
  already associated to WiFi, the state is usually `CONNECTED` immediately.
- Teardown via `addExitProc` (newlib `atexit`) registered at init time — same
  mechanism `ctru3ds.nim` uses. Order: `sceNetCtlTerm` → `sceNetTerm` →
  `sceSysmoduleUnloadModule(NET)`. The pool is intentionally not freed (process
  exiting), matching the 3DS SOC buffer.

## Socket creation: `sceNetSocket` (Path B) vs the BSD `else` (Path A)

netty calls `newSocket(Domain.AF_INET, SockType.SOCK_DGRAM, Protocol.IPPROTO_UDP,
buffered=false)` (`src/netty.nim:495`). The 3DS branch already replaced this with a
direct libctru `socket()` fd wrapped by `newSocket(fd, …)`. Add a **third** branch
(the existing site is already a 2-way `when defined(ds3)`/`else`; make it 3-way):

```nim
result.address = address
when defined(ds3):
  ensureSoc()
  let fd = ctruUdpSocket()
  if fd.int < 0: raise newException(OSError, "netty: socket() failed on 3DS: " & socErr())
  result.socket = newSocket(fd.SocketHandle, Domain.AF_INET, SockType.SOCK_DGRAM,
                            Protocol.IPPROTO_UDP, buffered = false)
elif defined(vita):
  ensureNet()                                  # sysmodule + sceNetInit + sceNetCtlInit
  let fd = vitaUdpSocket()                      # sceNetSocket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
  if fd.int < 0: raise newException(OSError, "netty: sceNetSocket failed: " & netErr())
  result.socket = newSocket(fd.SocketHandle, Domain.AF_INET, SockType.SOCK_DGRAM,
                            Protocol.IPPROTO_UDP, buffered = false)
else:
  result.socket = newSocket(Domain.AF_INET, SockType.SOCK_DGRAM,
                            Protocol.IPPROTO_UDP, buffered = false)
```

Wrapping the raw `sceNet` fd in Nim's `newSocket(fd, …)` keeps `reactor.socket` a
`Socket` so the rest of netty is structurally unchanged — but note that on Path B,
**netty must never call Nim's `net` send/recv/bind on that fd** (they'd lower to
newlib, not `sceNet`); every I/O site is branched to the `vitanet` procs (§03).
The wrap exists only to satisfy the field type and let `getFd()` hand the int fd to
the `vitanet` calls — the same pattern the 3DS branch uses.

> If the §01 spike proves **Path A** (BSD layer links and runs), the `elif
> defined(vita)` socket branch collapses toward the desktop `else` (just keep
> `ensureNet()` before it), and §03's send/recv branches are unnecessary. Plan for
> Path B; delete the extra surface if A wins.

## Non-blocking: `SO_NBIO`, not `fcntl`

netty sets `result.socket.getFd().setBlocking(false)` (`src/netty.nim:509`). On
Path B that lowers to `fcntl`, which `sceNet` fds don't honour. Replace under
`when defined(vita)` with:

```nim
var one: cint = 1
discard sceNetSetsockopt(fd, SCE_NET_SOL_SOCKET, SCE_NET_SO_NBIO, addr one, sizeof(one).uint32)
```

(`SCE_NET_SOL_SOCKET = 0xFFFF`, `SCE_NET_SO_NBIO = 0x1100`, both confirmed in
`psp2common/net.h`.) Non-blocking is what lets `readParts`' `for _ in 0 ..< 1000`
recv loop drain and `break` on "nothing to read" — §03 maps `sceNetRecvfrom`'s
negative return to that `break`, exactly as `recvFrom3ds` does.

## The FFI shim — `src/netty/vitanet.nim` (new)

Hand-rolled, scoped, `{.importc, header: "<psp2/...>".}` — the direct analogue of
`src/netty/ctru3ds.nim`. Keep it minimal: net bring-up + the socket calls netty's
runtime needs. **No nimble package dependency** — every reference repo hand-rolls.

```nim
## Minimal VitaSDK sceNet FFI for netty's PS Vita socket layer.
##
## Compiled only under `-d:vita`. netty imports this from `netty.nim` behind a
## `when defined(vita)` guard, so desktop builds never see it. Parallels
## src/netty/ctru3ds.nim. Numeric-IP only (no DNS) — exactly netty's use here.

import std/exitprocs

const
  SCE_SYSMODULE_NET     = 0x0001'u16
  SCE_NET_AF_INET       = 2.cint
  SCE_NET_SOCK_DGRAM    = 2.cint
  SCE_NET_IPPROTO_UDP   = 17.cint
  SCE_NET_SOL_SOCKET    = 0xFFFF.cint
  SCE_NET_SO_NBIO       = 0x1100.cint
  SCE_NETCTL_STATE_CONNECTED = 3.cint
  NetPoolSize           = 0x100000.cint   ## 1 MiB sceNet memory pool.

type
  SceNetInitParam {.importc: "SceNetInitParam", header: "<psp2/net/net.h>", bycopy.} = object
    memory: pointer
    size: cint
    flags: cint

proc sceSysmoduleLoadModule(id: uint16): cint {.importc, header: "<psp2/sysmodule.h>".}
proc sceSysmoduleUnloadModule(id: uint16): cint {.importc, header: "<psp2/sysmodule.h>".}

proc sceNetInit(p: ptr SceNetInitParam): cint {.importc, header: "<psp2/net/net.h>".}
proc sceNetTerm(): cint {.importc, header: "<psp2/net/net.h>".}
proc sceNetSocket(name: cstring, domain, typ, protocol: cint): cint
  {.importc, header: "<psp2/net/net.h>".}
proc sceNetSetsockopt*(s, level, optname: cint, optval: pointer, optlen: uint32): cint
  {.importc, header: "<psp2/net/net.h>".}
proc sceNetSocketClose(s: cint): cint {.importc, header: "<psp2/net/net.h>".}

proc sceNetCtlInit(): cint {.importc, header: "<psp2/net/netctl.h>".}
proc sceNetCtlTerm() {.importc, header: "<psp2/net/netctl.h>".}
proc sceNetCtlInetGetState(state: ptr cint): cint {.importc, header: "<psp2/net/netctl.h>".}

proc sceKernelDelayThread(us: uint32) {.importc, header: "<psp2/kernel/threadmgr.h>".}

# sce* calls return negative SCE error codes; surface the hex for netty messages.
proc netErr*(lastRc: cint = 0): string = "sceNet rc=0x" & toHex(lastRc)

var
  netPool: pointer
  netInited = false

proc vitaNetInit(): bool =
  if sceSysmoduleLoadModule(SCE_SYSMODULE_NET) < 0: return false
  netPool = alloc0(NetPoolSize)            # stays alive until process exit
  if netPool == nil: return false
  var p = SceNetInitParam(memory: netPool, size: NetPoolSize, flags: 0)
  if sceNetInit(addr p) < 0: return false
  if sceNetCtlInit() < 0: return false
  # Bounded, best-effort wait for link-up (skip on already-associated WiFi / Vita3K).
  var st: cint = 0
  for _ in 0 ..< 100:
    if sceNetCtlInetGetState(addr st) == 0 and st == SCE_NETCTL_STATE_CONNECTED: break
    sceKernelDelayThread(50_000)            # 50 ms
  result = true

proc vitaNetExit() =
  sceNetCtlTerm()
  discard sceNetTerm()
  discard sceSysmoduleUnloadModule(SCE_SYSMODULE_NET)
  # Pool intentionally not freed: the process is exiting.

proc ensureNet*() =
  ## Called by netty before the first socket is created. Runs once.
  if netInited: return
  if vitaNetInit():
    netInited = true
    addExitProc(vitaNetExit)
  else:
    raise newException(OSError, "netty: Vita network bring-up failed (sceNet)")

proc vitaUdpSocket*(): cint =
  sceNetSocket("netty", SCE_NET_AF_INET, SCE_NET_SOCK_DGRAM, SCE_NET_IPPROTO_UDP)
```

(The address-building + send/recv/bind procs — `vitaBind`, `rawSendVita`,
`recvFromVita`, `localPortVita` — live alongside these and are specified in §03,
because they hinge on the `SceNetSockaddrIn` layout. `toHex` is from `std/strutils`;
import it in the shim.) Confirm the exact `psp2/kernel/threadmgr.h` path for
`sceKernelDelayThread` against the installed header when implementing.

## Timing/RNG note (runtime-gated — confirm on hardware)

`getMonoTime().ticks` (RNG seed) and `epochTime()` (the tick clock driving
ACK/resend at `ackTime=0.25s` and `connTimeout=10s`) come from
`std/monotimes`/`times` → `clock_gettime`/`gettimeofday`. On 3DS libctru was
confirmed to implement these for real; **on Vita+newlib this is unconfirmed.**
Two explicit items:
1. Confirm advancing `reactor.time` values on Vita3K/hardware (§07) — do not
   re-engineer the clock pre-emptively.
2. Ensure the empty `librt.a` stub (§04), if needed, only satisfies the injected
   `-lrt` flag and does **not** shadow a real newlib/Sce `clock_gettime`. Same
   shadowing hazard the 3DS plan flagged.
