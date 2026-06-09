## Minimal libctru FFI for netty's Nintendo 3DS socket layer.
##
## Compiled only under `-d:ds3`. netty imports this from `netty.nim` behind a
## `when defined(ds3)` guard, so desktop builds never see it.
##
## It exists because Nim's `std/net`/`std/nativesockets` cannot drive 3DS sockets
## as-is:
##   * `createNativeSocket` ORs in `SOCK_CLOEXEC`, undefined in libctru → C error;
##   * SOCU rejects a nonzero protocol, so the socket must be created with 0
##     (libctru issue #250; the official devkitPro example passes IPPROTO_IP == 0);
##   * sockets only work after the AC (network) + SOC services are initialised;
##   * libctru's `getaddrinfo` is incomplete, so bind/send use `inet_aton` and a
##     hand-built `sockaddr_in` to stay off the resolver entirely.
##
## All of the above is numeric-IP only — which is exactly netty's use here (a 3DS
## client talking to a known LAN IP). No DNS.

{.passC: "-I/opt/devkitpro/libctru/include".}

import std/exitprocs

# --- C constants (imported so we get the real macro values, not Nim's Domain
#     enum ordinals which differ from the OS socket constants) ---
var
  AF_INET {.importc, header: "<sys/socket.h>".}: cint
  SOCK_DGRAM {.importc, header: "<sys/socket.h>".}: cint

# --- AC service: network availability ---
proc acInit(): int32 {.importc, header: "<3ds.h>".}
proc acExit() {.importc, header: "<3ds.h>".}
proc ACU_GetWifiStatus(status: ptr uint32): int32 {.importc, header: "<3ds.h>".}
proc svcSleepThread(ns: int64) {.importc, header: "<3ds.h>".}

# --- SOC service: sockets ---
proc socInit(contextAddr: ptr uint32, contextSize: uint32): int32
  {.importc, header: "<3ds.h>".}
proc socExit(): int32 {.importc, header: "<3ds.h>".}

# Use the real C structs (correct layout/ABI, and so inet_ntoa accepts in_addr).
type
  InAddr {.importc: "struct in_addr", header: "<netinet/in.h>".} = object
    s_addr: uint32
  SockAddrIn {.importc: "struct sockaddr_in", header: "<netinet/in.h>".} = object
    sin_family: uint16
    sin_port: uint16
    sin_addr: InAddr
    sin_zero: array[8, byte]

# --- BSD socket calls (used directly to bypass Nim's socket creation/resolver) ---
proc c_socket(domain, typ, protocol: cint): cint
  {.importc: "socket", header: "<sys/socket.h>".}
proc c_bind(fd: cint, a: pointer, n: uint32): cint
  {.importc: "bind", header: "<sys/socket.h>".}
proc c_sendto(fd: cint, buf: pointer, n: csize_t, flags: cint,
              dst: pointer, dstlen: uint32): clong
  {.importc: "sendto", header: "<sys/socket.h>".}
proc c_recvfrom(fd: cint, buf: pointer, n: csize_t, flags: cint,
                src: pointer, srclen: ptr uint32): clong
  {.importc: "recvfrom", header: "<sys/socket.h>".}
proc c_getsockname(fd: cint, a: pointer, n: ptr uint32): cint
  {.importc: "getsockname", header: "<sys/socket.h>".}

proc htons(x: uint16): uint16 {.importc, header: "<arpa/inet.h>".}
proc ntohs(x: uint16): uint16 {.importc, header: "<arpa/inet.h>".}
proc inet_aton(cp: cstring, inp: pointer): cint
  {.importc, header: "<arpa/inet.h>".}
proc inet_ntoa(inp: InAddr): cstring {.importc, header: "<arpa/inet.h>".}
proc gethostid(): clong {.importc, header: "<unistd.h>".}

proc memalign(align: csize_t, size: csize_t): pointer
  {.importc, header: "<malloc.h>".}

var errno {.importc, header: "<errno.h>".}: cint
proc strerror(e: cint): cstring {.importc, header: "<string.h>".}

proc socErr*(): string =
  ## Last C errno as "<n> <text>", for enriching netty's 3DS error messages.
  $errno & " " & $strerror(errno)

const
  SocAlign = 0x1000
  SocBufferSize = 0x100000'u32   ## 1 MiB, a multiple of 0x1000.

var
  socBuf: ptr uint32
  socInited = false

proc soc3dsInit(): bool =
  ## Bring up AC (wait for WiFi association) then SOC. Idempotent.
  if acInit() != 0:
    return false
  # Wait, bounded (~5s), for WiFi *AP association* — deliberately NOT
  # acWaitInternetConnection(), which waits for internet and would block forever
  # on an isolated test LAN. After the timeout, proceed best-effort: the Homebrew
  # Launcher usually leaves WiFi associated already.
  var status: uint32 = 0
  for _ in 0 ..< 100:
    if ACU_GetWifiStatus(addr status) == 0 and status > 0:
      break
    svcSleepThread(50_000_000)   # 50 ms
  socBuf = cast[ptr uint32](memalign(SocAlign.csize_t, SocBufferSize.csize_t))
  if socBuf == nil:
    return false
  result = socInit(socBuf, SocBufferSize) == 0

proc soc3dsExit() =
  discard socExit()
  acExit()
  # SOC buffer intentionally not freed: the process is exiting.

proc ensureSoc*() =
  ## Called by netty before the first socket is created. Runs once.
  if socInited:
    return
  if soc3dsInit():
    socInited = true
    addExitProc(soc3dsExit)
  else:
    raise newException(OSError, "netty: 3DS network bring-up failed (ac/soc)")

proc ctruUdpSocket*(): cint =
  ## A UDP socket created the way SOCU accepts it: protocol 0, no SOCK_CLOEXEC.
  c_socket(AF_INET, SOCK_DGRAM, 0.cint)

proc bindAny3ds*(fd: cint, port: uint16): bool =
  ## Replacement for `socket.bindAddr` that avoids getAddrInfo, for a 3DS server
  ## (a specific port). Binds the device's own IP via gethostid() on that port —
  ## SOCU rejects INADDR_ANY, so the libctru examples bind gethostid() too. A
  ## client (ephemeral port 0) skips bind entirely; sendto auto-binds.
  var sa: SockAddrIn
  sa.sin_family = AF_INET.uint16
  sa.sin_port = htons(port)
  sa.sin_addr.s_addr = cast[uint32](gethostid())
  result = c_bind(fd, addr sa, sizeof(sa).uint32) == 0

proc rawSend3ds*(fd: cint, host: string, port: uint16, data: string) =
  ## Replacement for `socket.sendTo` that avoids getAddrInfo. Numeric host only.
  if data.len == 0:
    return
  var sa: SockAddrIn
  sa.sin_family = AF_INET.uint16
  sa.sin_port = htons(port)
  if inet_aton(host.cstring, addr sa.sin_addr) == 0:
    return  # not a dotted-quad; DNS is unsupported on this path
  discard c_sendto(fd, unsafeAddr data[0], data.len.csize_t, 0,
                   addr sa, sizeof(sa).uint32)

proc recvFrom3ds*(fd: cint, buf: var string, maxLen: int,
                  host: var string, port: var uint16): int =
  ## Replacement for `socket.recvFrom`. Avoids Nim's net.recvFrom, which
  ## references `struct sockaddr_in6` (libctru has no IPv6). Returns the byte
  ## count, or a negative value when there is nothing to read (EWOULDBLOCK).
  if buf.len < maxLen:
    buf.setLen(maxLen)
  var
    sa: SockAddrIn
    salen = sizeof(sa).uint32
  let n = c_recvfrom(fd, addr buf[0], maxLen.csize_t, 0, addr sa, addr salen)
  if n < 0:
    return n.int
  buf.setLen(n.int)
  host = $inet_ntoa(sa.sin_addr)
  port = ntohs(sa.sin_port)
  result = n.int

proc localPort3ds*(fd: cint): uint16 =
  ## Replacement for the port half of `getLocalAddr` (getsockname; no in6).
  var
    sa: SockAddrIn
    salen = sizeof(sa).uint32
  if c_getsockname(fd, addr sa, addr salen) == 0:
    result = ntohs(sa.sin_port)
