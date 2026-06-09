## Minimal VitaSDK sceNet FFI for netty's Sony PS Vita socket layer.
##
## Compiled only under `-d:vita`. netty imports this from `netty.nim` behind a
## `when defined(vita)` guard, so desktop builds never see it. It is the direct
## analogue of `src/netty/ctru3ds.nim` for the Vita's `sceNet` service.
##
## It exists because Nim's `std/net`/`std/nativesockets` cannot drive Vita sockets:
##   * `createNativeSocket` references `SOCK_CLOEXEC` / `IPPROTO_RAW` /
##     `IPPROTO_ICMPV6`, none defined in VitaSDK's newlib → C compile errors;
##   * the BSD wrappers still require the net stack to be brought up first
##     (`sceSysmoduleLoadModule(NET)` + `sceNetInit(pool)` + `sceNetCtlInit`);
##   * `sceNet` uses its own `SceNetSockaddrIn` (NOT BSD `sockaddr_in`: a 1-byte
##     `sin_family`, plus `sin_len` and `sin_vport`) and has no `getaddrinfo`, so
##     bind/send build the address numerically via `sceNetInetPton`/`sceNetHtons`.
##
## All of the above is numeric-IP only — exactly netty's use here (a Vita client
## talking to a known LAN IP). No DNS. See .agents/plans/vita-support/.

import std/[exitprocs, strutils]

const
  SCE_SYSMODULE_NET          = 0x0001'u16
  SCE_NET_AF_INET            = 2.cint
  SCE_NET_SOCK_DGRAM         = 2.cint
  SCE_NET_IPPROTO_UDP        = 17.cint
  SCE_NET_SOL_SOCKET         = 0xFFFF.cint
  SCE_NET_SO_NBIO            = 0x1100.cint
  SCE_NETCTL_STATE_CONNECTED = 3.cint
  NetPoolSize                = 0x100000.cint   ## 1 MiB sceNet memory pool.

# --- sceNet structs (imported BY NAME so the C ABI is authoritative) ---
type
  SceNetInitParam {.importc: "SceNetInitParam", header: "<psp2/net/net.h>", bycopy.} = object
    memory: pointer
    size: cint
    flags: cint
  SceNetInAddr {.importc: "SceNetInAddr", header: "<psp2/net/net.h>", bycopy.} = object
    s_addr: uint32
  SceNetSockaddrIn {.importc: "SceNetSockaddrIn", header: "<psp2/net/net.h>", bycopy.} = object
    sin_len: uint8
    sin_family: uint8
    sin_port: uint16
    sin_addr: SceNetInAddr
    sin_vport: uint16
    sin_zero: array[6, char]

# --- sysmodule: load/unload the NET module ---
proc sceSysmoduleLoadModule(id: uint16): cint {.importc, header: "<psp2/sysmodule.h>".}
proc sceSysmoduleUnloadModule(id: uint16): cint {.importc, header: "<psp2/sysmodule.h>".}

# --- sceNet: init + sockets ---
proc sceNetInit(p: ptr SceNetInitParam): cint {.importc, header: "<psp2/net/net.h>".}
proc sceNetTerm(): cint {.importc, header: "<psp2/net/net.h>".}
proc sceNetSocket(name: cstring, domain, typ, protocol: cint): cint
  {.importc, header: "<psp2/net/net.h>".}
proc sceNetSetsockopt(s, level, optname: cint, optval: pointer, optlen: uint32): cint
  {.importc, header: "<psp2/net/net.h>".}
proc sceNetBind(s: cint, a: pointer, n: uint32): cint
  {.importc, header: "<psp2/net/net.h>".}
proc sceNetSendto(s: cint, buf: pointer, n: csize_t, flags: cint,
                  to: pointer, tolen: uint32): clong {.importc, header: "<psp2/net/net.h>".}
proc sceNetRecvfrom(s: cint, buf: pointer, n: csize_t, flags: cint,
                    frm: pointer, fromlen: ptr uint32): clong
  {.importc, header: "<psp2/net/net.h>".}
proc sceNetGetsockname(s: cint, name: pointer, namelen: ptr uint32): cint
  {.importc, header: "<psp2/net/net.h>".}
proc sceNetInetPton(af: cint, src: cstring, dst: pointer): cint
  {.importc, header: "<psp2/net/net.h>".}
proc sceNetInetNtop(af: cint, src: pointer, dst: cstring, size: uint32): cstring
  {.importc, header: "<psp2/net/net.h>".}
proc sceNetHtons(host16: uint16): uint16 {.importc, header: "<psp2/net/net.h>".}

# --- sceNetCtl: link state ---
proc sceNetCtlInit(): cint {.importc, header: "<psp2/net/netctl.h>".}
proc sceNetCtlTerm() {.importc, header: "<psp2/net/netctl.h>".}
proc sceNetCtlInetGetState(state: ptr cint): cint {.importc, header: "<psp2/net/netctl.h>".}

proc sceKernelDelayThread(us: uint32) {.importc, header: "<psp2/kernel/threadmgr.h>".}

var lastRc: cint = 0

proc netErr*(): string =
  ## Last sceNet return code as hex, for enriching netty's Vita error messages.
  "sceNet rc=0x" & toHex(lastRc)

var
  netPool: pointer
  netInited = false

proc vitaNetInit(): bool =
  ## Bring up the NET sysmodule, sceNet (1 MiB pool), and sceNetCtl. Idempotent.
  lastRc = sceSysmoduleLoadModule(SCE_SYSMODULE_NET)
  if lastRc < 0:
    return false
  netPool = alloc0(NetPoolSize)           # stays alive until process exit
  if netPool == nil:
    return false
  var p = SceNetInitParam(memory: netPool, size: NetPoolSize, flags: 0)
  lastRc = sceNetInit(addr p)
  if lastRc < 0:
    return false
  lastRc = sceNetCtlInit()
  if lastRc < 0:
    return false
  # Bounded (~5 s), best-effort wait for link-up. Deliberately NOT a blocking
  # "wait for internet" — on an isolated test LAN that would never satisfy, and
  # an already-associated Vita / Vita3K reports CONNECTED immediately.
  var st: cint = 0
  for _ in 0 ..< 100:
    if sceNetCtlInetGetState(addr st) == 0 and st == SCE_NETCTL_STATE_CONNECTED:
      break
    sceKernelDelayThread(50_000)          # 50 ms
  result = true

proc vitaNetExit() =
  sceNetCtlTerm()
  discard sceNetTerm()
  discard sceSysmoduleUnloadModule(SCE_SYSMODULE_NET)
  # Pool intentionally not freed: the process is exiting.

proc ensureNet*() =
  ## Called by netty before the first socket is created. Runs once.
  if netInited:
    return
  if vitaNetInit():
    netInited = true
    addExitProc(vitaNetExit)
  else:
    raise newException(OSError, "netty: Vita network bring-up failed: " & netErr())

proc vitaUdpSocket*(): cint =
  ## A UDP socket via sceNet, set non-blocking (SO_NBIO) so netty's recv loop can
  ## drain and break on "nothing to read" — fcntl/O_NONBLOCK does not reach sceNet.
  result = sceNetSocket("netty", SCE_NET_AF_INET, SCE_NET_SOCK_DGRAM, SCE_NET_IPPROTO_UDP)
  lastRc = result
  if result >= 0:
    var one: cint = 1
    discard sceNetSetsockopt(result, SCE_NET_SOL_SOCKET, SCE_NET_SO_NBIO,
                             addr one, sizeof(one).uint32)

proc makeAddr(host: string, port: uint16, sa: var SceNetSockaddrIn): bool =
  ## Build a numeric SceNetSockaddrIn (dotted-quad only; no DNS on this path).
  zeroMem(addr sa, sizeof(sa))
  sa.sin_len = sizeof(sa).uint8
  sa.sin_family = SCE_NET_AF_INET.uint8
  sa.sin_port = sceNetHtons(port)
  result = sceNetInetPton(SCE_NET_AF_INET, host.cstring, addr sa.sin_addr) == 1

proc vitaBind*(fd: cint, port: uint16): bool =
  ## Server only (specific port): bind INADDR_ANY:port. sceNet accepts INADDR_ANY
  ## (unlike 3DS SOCU). A client (ephemeral port 0) must NOT call this — sceNetSendto
  ## auto-binds, mirroring the 3DS client path.
  var sa: SceNetSockaddrIn
  zeroMem(addr sa, sizeof(sa))
  sa.sin_len = sizeof(sa).uint8
  sa.sin_family = SCE_NET_AF_INET.uint8
  sa.sin_port = sceNetHtons(port)
  sa.sin_addr.s_addr = 0                  # INADDR_ANY
  lastRc = sceNetBind(fd, addr sa, sizeof(sa).uint32)
  result = lastRc == 0

proc rawSendVita*(fd: cint, host: string, port: uint16, data: string) =
  ## Replacement for `socket.sendTo` that avoids getAddrInfo. Numeric host only.
  if data.len == 0:
    return
  var sa: SceNetSockaddrIn
  if not makeAddr(host, port, sa):
    return  # not a dotted-quad; DNS is unsupported on this path
  discard sceNetSendto(fd, unsafeAddr data[0], data.len.csize_t, 0,
                       addr sa, sizeof(sa).uint32)

proc recvFromVita*(fd: cint, buf: var string, maxLen: int,
                   host: var string, port: var uint16): int =
  ## Replacement for `socket.recvFrom`. Returns the byte count, or a negative
  ## value when there is nothing to read (EWOULDBLOCK) — caller breaks, exactly
  ## as netty's readParts does on the 3DS path.
  if buf.len < maxLen:
    buf.setLen(maxLen)
  var
    sa: SceNetSockaddrIn
    salen = sizeof(sa).uint32
  let n = sceNetRecvfrom(fd, addr buf[0], maxLen.csize_t, 0, addr sa, addr salen)
  if n < 0:
    return n.int
  buf.setLen(n.int)
  var ipbuf = newString(16)
  if sceNetInetNtop(SCE_NET_AF_INET, addr sa.sin_addr, ipbuf.cstring, 16) != nil:
    host = $ipbuf.cstring
  else:
    host = ""
  # Informational only: netty matches inbound packets by connId, not by host.
  port = sceNetHtons(sa.sin_port)          # htons is its own inverse (16-bit swap)
  result = n.int

proc localPortVita*(fd: cint): uint16 =
  ## Replacement for the port half of `getLocalAddr` (getsockname; no IPv6).
  var
    sa: SceNetSockaddrIn
    salen = sizeof(sa).uint32
  if sceNetGetsockname(fd, addr sa, addr salen) == 0:
    result = sceNetHtons(sa.sin_port)
