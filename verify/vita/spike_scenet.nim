## §01 Path B probe — do the sceNet FFI symbols compile+link on VitaSDK?
##
## Standalone (no netty): exercises exactly the FFI surface src/netty/vitanet.nim
## will use — sysmodule load, sceNetInit(pool), sceNetCtlInit, sceNetSocket,
## sceNetSetsockopt(SO_NBIO), sceNetBind, sceNetSendto, sceNetRecvfrom,
## SceNetSockaddrIn via sceNetInetPton/sceNetHtons. A clean link proves the stub
## set + struct ABI; it does NOT prove bytes move (hardware-gated, §07).
##
##   nim c -d:vita -d:release verify/vita/spike_scenet.nim

const
  SCE_SYSMODULE_NET     = 0x0001'u16
  SCE_NET_AF_INET       = 2.cint
  SCE_NET_SOCK_DGRAM    = 2.cint
  SCE_NET_IPPROTO_UDP   = 17.cint
  SCE_NET_SOL_SOCKET    = 0xFFFF.cint
  SCE_NET_SO_NBIO       = 0x1100.cint
  SCE_NETCTL_STATE_CONNECTED = 3.cint
  NetPoolSize           = 0x100000.cint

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

proc sceSysmoduleLoadModule(id: uint16): cint {.importc, header: "<psp2/sysmodule.h>".}
proc sceSysmoduleUnloadModule(id: uint16): cint {.importc, header: "<psp2/sysmodule.h>".}
proc sceNetInit(p: ptr SceNetInitParam): cint {.importc, header: "<psp2/net/net.h>".}
proc sceNetTerm(): cint {.importc, header: "<psp2/net/net.h>".}
proc sceNetSocket(name: cstring, domain, typ, protocol: cint): cint {.importc, header: "<psp2/net/net.h>".}
proc sceNetSetsockopt(s, level, optname: cint, optval: pointer, optlen: uint32): cint {.importc, header: "<psp2/net/net.h>".}
proc sceNetSocketClose(s: cint): cint {.importc, header: "<psp2/net/net.h>".}
proc sceNetBind(s: cint, a: pointer, n: uint32): cint {.importc, header: "<psp2/net/net.h>".}
proc sceNetSendto(s: cint, buf: pointer, n: csize_t, flags: cint, to: pointer, tolen: uint32): clong {.importc, header: "<psp2/net/net.h>".}
proc sceNetRecvfrom(s: cint, buf: pointer, n: csize_t, flags: cint, frm: pointer, fromlen: ptr uint32): clong {.importc, header: "<psp2/net/net.h>".}
proc sceNetInetPton(af: cint, src: cstring, dst: pointer): cint {.importc, header: "<psp2/net/net.h>".}
proc sceNetHtons(host16: uint16): uint16 {.importc, header: "<psp2/net/net.h>".}
proc sceNetCtlInit(): cint {.importc, header: "<psp2/net/netctl.h>".}
proc sceNetCtlTerm() {.importc, header: "<psp2/net/netctl.h>".}
proc sceNetCtlInetGetState(state: ptr cint): cint {.importc, header: "<psp2/net/netctl.h>".}

proc main() =
  discard sceSysmoduleLoadModule(SCE_SYSMODULE_NET)
  var pool = alloc0(NetPoolSize)
  var p = SceNetInitParam(memory: pool, size: NetPoolSize, flags: 0)
  discard sceNetInit(addr p)
  discard sceNetCtlInit()
  var st: cint
  discard sceNetCtlInetGetState(addr st)
  let connected = st == SCE_NETCTL_STATE_CONNECTED

  let fd = sceNetSocket("netty", SCE_NET_AF_INET, SCE_NET_SOCK_DGRAM, SCE_NET_IPPROTO_UDP)
  var one: cint = 1
  discard sceNetSetsockopt(fd, SCE_NET_SOL_SOCKET, SCE_NET_SO_NBIO, addr one, sizeof(one).uint32)

  var sa: SceNetSockaddrIn
  sa.sin_len = sizeof(sa).uint8
  sa.sin_family = SCE_NET_AF_INET.uint8
  sa.sin_port = sceNetHtons(1999'u16)
  discard sceNetInetPton(SCE_NET_AF_INET, "10.0.0.1".cstring, addr sa.sin_addr)
  discard sceNetBind(fd, addr sa, sizeof(sa).uint32)

  let msg = "ping"
  discard sceNetSendto(fd, unsafeAddr msg[0], msg.len.csize_t, 0, addr sa, sizeof(sa).uint32)

  var buf = newString(1024)
  var salen = sizeof(sa).uint32
  discard sceNetRecvfrom(fd, addr buf[0], 1024, 0, addr sa, addr salen)

  discard sceNetSocketClose(fd)
  sceNetCtlTerm()
  discard sceNetTerm()
  discard sceSysmoduleUnloadModule(SCE_SYSMODULE_NET)
  # touch `connected` so the compiler keeps the state query
  if connected: discard

main()
