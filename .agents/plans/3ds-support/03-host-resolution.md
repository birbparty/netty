# §03 — Host-resolution bypass (the subtle runtime killer)

## The risk — two unprotected resolver calls

netty addresses peers by string host + port, and Nim's `net` calls
`getAddrInfo` in two places that run on the 3DS:

1. **Construction:** `newReactor` → `socket.bindAddr(port, host)`
   (`src/netty.nim:470`). Confirmed in Nim's `net.nim`: `bindAddr` **always**
   calls `getAddrInfo(realaddr, port, domain)` — even when the address is `""`
   (it substitutes `"0.0.0.0"`) and even for a literal `"0.0.0.0"`. There is no
   direct-sockaddr path. So the buggy resolver runs **before any packet moves**;
   if it misbehaves, the reactor raises at line 470 and the port is dead at
   construction. **This is the real first blocker** — easy to miss because §03
   originally only looked at the send path.
2. **Every send:** `rawSend` → `socket.sendTo(address.host, address.port, ...)`
   (`src/netty.nim:196`). Nim's `sendTo` calls `getAddrInfo` on **every** call.

`connect` (`src/netty.nim:406-414`) is a pure `func` that does **no** resolution —
it only stores the `Address`; the resolution happens later in `rawSend`. So the
two surfaces to branch are **bindAddr** and **sendTo**, not `connect`.

On 3DS, libctru *provides* `getaddrinfo` (`netdb.h`, `AI_NUMERICHOST 0x04`) **but
its implementation is incomplete** and — confirmed in `soc_getaddrinfo.c` —
issues an SOC IPC round-trip even for numeric hosts (no client-side numeric
shortcut), plus a historical `ai_addrlen` quirk. It links cleanly and may
misbehave at runtime: the worst failure class — green build, dead socket.

Our validation uses **numeric IPs only** (the 3DS connects to this machine's
known LAN IP, e.g. `10.0.0.x` / `192.168.x.x`), so we never need DNS — only
parsing a dotted-quad into a `sockaddr_in`. That is trivial and reliable via
`inet_aton`, confirmed in libctru `soc_inet_aton.c` to be a **pure local string
parser** (no SOC/syscall).

## Strategy: design the bypass in; the stdlib path is unverifiable off-hardware

The §01 spike can only link-check this — libctru's `getaddrinfo` runtime
behaviour needs hardware (no SOC in the emulator). So **build the numeric bypass
in from the start** rather than betting the port on the stdlib path working.
Optionally, if hardware shows stdlib `bindAddr`/`sendTo` work end-to-end on a
numeric host, the bypass can be left as defensive code — but do not assume it.

## The numeric-IP path (bind + send)

Add to the ctru FFI shim (§02) or a small `src/netty/netaddr3ds.nim`. Note:
`sockaddr_in` is hand-declared below; on libctru it is `sin_family` (uint16, no
`sin_len`), `sin_port` (uint16), `sin_addr` (uint32), `sin_zero[8]` — verified
against `netinet/in.h`. Importc-ing the real `struct sockaddr_in` is even safer if
you prefer the C layout.

```nim
when defined(ds3):
  type
    InAddr {.importc: "struct in_addr", header: "<netinet/in.h>".} = object
      s_addr: uint32
    SockAddrIn {.importc: "struct sockaddr_in", header: "<netinet/in.h>".} = object
      sin_family: uint16
      sin_port: uint16
      sin_addr: InAddr
      # sin_zero padding handled by importc layout

  proc inet_aton(cp: cstring, inp: ptr InAddr): cint
    {.importc, header: "<arpa/inet.h>".}
  proc htons(x: uint16): uint16 {.importc, header: "<arpa/inet.h>".}  # inline; header makes it link
  proc c_bind(fd: cint, a: ptr SockAddrIn, n: uint32): cint
    {.importc: "bind", header: "<sys/socket.h>".}
  proc c_sendto(fd: cint, buf: pointer, n: csize_t, flags: cint,
                dst: ptr SockAddrIn, dstlen: uint32): clong
    {.importc: "sendto", header: "<sys/socket.h>".}

  const INADDR_ANY = 0'u32

  proc bindAny3ds(fd: cint, port: Port): bool =
    ## Replaces socket.bindAddr — no getAddrInfo. NOTE (hardware finding): SOCU
    ## rejects bind(INADDR_ANY:0). Bind the device's own IP via gethostid(), as
    ## the libctru examples do, and only for a *specific* port (a 3DS server).
    var sa: SockAddrIn
    sa.sin_family = AF_INET.uint16
    sa.sin_port = htons(port.uint16)
    sa.sin_addr.s_addr = cast[uint32](gethostid())
    result = c_bind(fd, addr sa, sizeof(sa).uint32) == 0

  proc rawSend3ds(fd: cint, host: string, port: Port, data: string) =
    var sa: SockAddrIn
    sa.sin_family = AF_INET.uint16
    sa.sin_port = htons(port.uint16)
    if inet_aton(host.cstring, addr sa.sin_addr) == 0:
      return  # not a numeric IP; DNS unsupported on this path
    if data.len > 0:
      discard c_sendto(fd, unsafeAddr data[0], data.len.csize_t, 0,
                       addr sa, sizeof(sa).uint32)
```

**Bind** — replace `result.socket.bindAddr(...)` (`src/netty.nim:470`). Hardware
finding: a UDP **client** (ephemeral port 0) must **skip** the explicit bind —
SOCU rejects `bind(INADDR_ANY:0)`, and `sendto` auto-binds an ephemeral port
anyway. Only bind for a specific port (a 3DS server):

```nim
when defined(ds3):
  if result.address.port != Port(0):           # client (port 0) skips bind
    if not bindAny3ds(result.socket.getFd().cint, result.address.port.uint16):
      raise newException(OSError, "netty: bind() failed on 3DS: " & socErr())
else:
  result.socket.bindAddr(result.address.port, result.address.host)
```

`getLocalAddr()` (line 472) uses `getsockname` + `inet_ntoa`, **not**
`getaddrinfo`, so it needs no bypass (just SOC up, which it is).

**Send** — branch `rawSend` (`src/netty.nim:190`):

```nim
proc rawSend(reactor: Reactor, address: Address, packet: string) =
  ...drop-rate debug check unchanged...
  when defined(ds3):
    rawSend3ds(reactor.socket.getFd().cint, address.host, address.port, packet)
  else:
    try: reactor.socket.sendTo(address.host, address.port, packet)
    except: return
```

> **Also `sendMagic` (`src/netty.nim:422-434`).** Used by `disconnect` and
> `punchThrough`, it calls `socket.sendTo(...)` **directly** (not via `rawSend`)
> and has **no** try/except, so its internal `getAddrInfo` would crash on 3DS.
> It is **not** on the validation happy path (data/ACK go `sendSpecial` → `rawSend`,
> line 247; the example exits via KEY_START, not `disconnect`). So either branch
> `sendMagic` through `rawSend3ds` too, or explicitly mark `disconnect`/
> `punchThrough` unsupported on 3DS in this iteration. Don't leave it as a latent
> crash with no note.

## Receive path — needs a branch, but for a *compile* reason (spike finding)

Two separate things about the recv path:

1. **Matching is NOT a problem.** netty matches inbound packets to connections
   **purely by the 32-bit `connId`** in the packet header: `getConn(part.connId)`
   (line 313) → `getConn` matches `conn.id == connId` (line 119). The
   source-address string is consulted **only** to stamp a *newly created*
   connection (line 316), never to route a reply to an existing one. So the
   client's reply (carrying the connId from `connect`) is matched regardless of
   how libctru formats the source host. There is no recv-side string-matching
   bug — an earlier draft claimed one; it was wrong.

2. **But `recvFrom` must still be bypassed (NEW — found by the §01 spike).**
   libctru has **no IPv6**, so `struct sockaddr_in6` is an incomplete type — and
   Nim's `net.recvFrom` *and* `nativesockets.getLocalAddr` both declare a
   `sockaddr_in6` for dual-stack handling, which fails to compile. Because Nim
   only emits *referenced* procs, the fix is to not call them on ds3: a raw
   `recvFrom3ds` (recvfrom + `inet_ntoa`/`ntohs`) replaces `socket.recvFrom` in
   `readParts`, and `localPort3ds` (getsockname) replaces `getLocalAddr` (line
   472). Same trick that lets the direct `socket()`/`bind`/`sendto` keep
   `createNativeSocket`/`bindAddr`/`sendTo` out of the build. (One more spike
   finding: `nativesockets`' module init references `AF_UNIX`, also absent in
   libctru → `--passC:"-DAF_UNIX=1"` in `nim.cfg`; netty never uses Unix sockets.)
   See `verify/ds3/SPIKE-RESULTS.md`.

## Keep the desktop path untouched

All branches are `when defined(ds3)`. Desktop/CI builds keep using stdlib `net`
exactly as today — no behavioural change, no risk to existing tests
(`tests/tests.nim`).

## Exit condition

The 3DS client's `sendTo` to this machine's numeric LAN IP arrives at the server
(server logs it), **and** the server's reply is matched back to the right
connection on the 3DS (reply prints on screen). Whether that's via stdlib
`getaddrinfo` or the `inet_aton` fallback, the round-trip is what proves §03.
