# §03 — Address build / host resolution (bind + send + recv)

netty builds addresses from a numeric host string and a port. On desktop, Nim's
`bindAddr`/`sendTo`/`recvFrom`/`getLocalAddr` do this via `getAddrInfo` and
`struct sockaddr_in`. `sceNet` has **no `getaddrinfo`** and uses its **own**
sockaddr layout, so — on Path B — each I/O site gets a `when defined(vita)` branch
that builds a `SceNetSockaddrIn` directly. This is the direct analogue of the 3DS
`inet_aton`/`sockaddr_in` bypass in `ctru3ds.nim`, and netty's numeric-only,
no-DNS use (a known LAN IP) makes it a perfect fit.

## ⚠ The layout trap: `SceNetSockaddrIn` is NOT BSD `sockaddr_in`

Confirmed in `psp2common/net.h`:

```c
typedef struct SceNetInAddr { unsigned int s_addr; } SceNetInAddr;

typedef struct SceNetSockaddrIn {
    unsigned char  sin_len;       // BSD-style length byte (NOT present in 3DS layout)
    unsigned char  sin_family;    // ONE byte — 3DS/Linux sockaddr_in uses a 2-byte family!
    unsigned short sin_port;      // network byte order
    SceNetInAddr   sin_addr;      // 4 bytes
    unsigned short sin_vport;     // sceNet "virtual port" — NOT in BSD layout
    char           sin_zero[6];
} SceNetSockaddrIn;               // 16 bytes total
```

You **cannot** reuse `ctru3ds.nim`'s `SockAddrIn` (which has `sin_family: uint16`
and `sin_zero[8]`, no `sin_len`, no `sin_vport`). Doing so silently shifts every
field — wrong port, wrong address, or a data-abort — and a compile will **not**
catch it. **Import the struct by name** so the C ABI is authoritative, exactly as
`ctru3ds.nim` imports `struct sockaddr_in` by name:

```nim
type
  SceNetInAddr {.importc: "SceNetInAddr", header: "<psp2/net/net.h>", bycopy.} = object
    s_addr: uint32
  SceNetSockaddrIn {.importc: "SceNetSockaddrIn", header: "<psp2/net/net.h>", bycopy.} = object
    sin_len: uint8
    sin_family: uint8
    sin_port: uint16
    sin_addr: SceNetInAddr
    sin_vport: uint16
    sin_zero: array[6, char]
```

Set `sin_len = sizeof(SceNetSockaddrIn).uint8` and `sin_family = SCE_NET_AF_INET`
(== 2) on every address you build. Leave `sin_vport = 0` (unused for plain UDP).

## The numeric address builder

```nim
proc sceNetInetPton(af: cint, src: cstring, dst: pointer): cint
  {.importc, header: "<psp2/net/net.h>".}
proc sceNetHtons(host16: uint16): uint16 {.importc, header: "<psp2/net/net.h>".}

proc makeAddr(host: string, port: uint16, sa: var SceNetSockaddrIn): bool =
  ## numeric dotted-quad only; no DNS on this path.
  zeroMem(addr sa, sizeof(sa))
  sa.sin_len = sizeof(sa).uint8
  sa.sin_family = SCE_NET_AF_INET.uint8
  sa.sin_port = sceNetHtons(port)
  result = sceNetInetPton(SCE_NET_AF_INET, host.cstring, addr sa.sin_addr) == 1
```

`sceNetInetPton` returns `1` on a valid conversion (POSIX `inet_pton` semantics),
so the numeric-bypass story is even cleaner than 3DS's `inet_aton` (which returns
nonzero on success) — there is no resolver call at all.

## The four branched I/O sites in `src/netty.nim`

Each is already a 2-way `when defined(ds3)`/`else`; make each **3-way** by adding
an `elif defined(vita)` that calls a `vitanet` proc. Mirror the 3DS branch shape
verbatim so review is a diff, not a rethink.

| Site (src/netty.nim) | 3DS branch | New Vita branch (in `vitanet.nim`) |
|---|---|---|
| `newReactor` bind (≈518) | `bindAny3ds(fd, port)` | `vitaBind(fd, port)` → `sceNetBind` on `INADDR_ANY:port`; **client (port 0) skips bind** — `sceNetSendto` auto-binds, same as 3DS |
| `rawSend` (≈454) | `rawSend3ds(fd, host, port, packet)` | `rawSendVita(fd, host, port, packet)` → `makeAddr` + `sceNetSendto` |
| `sendMagic` (≈199) | `rawSend3ds(...)` | `rawSendVita(...)` — **don't forget this site**; it backs `disconnect`/`punchThrough` and is a separate `sendTo` call from `rawSend` |
| `readParts` recv (≈284) | `recvFrom3ds(...)` | `recvFromVita(...)` → `sceNetRecvfrom`; negative return → `break` (EWOULDBLOCK-style) |
| `getLocalAddr` port (≈525) | `localPort3ds(fd)` | `localPortVita(fd)` → `sceNetGetsockname` (`SceNetSockaddrIn`, no IPv6) |

### `vitanet.nim` I/O procs (sketch, mirroring `ctru3ds.nim`)

```nim
proc sceNetBind(s: cint, a: pointer, n: uint32): cint {.importc, header: "<psp2/net/net.h>".}
proc sceNetSendto(s: cint, buf: pointer, n: csize_t, flags: cint,
                  to: pointer, tolen: uint32): clong {.importc, header: "<psp2/net/net.h>".}
proc sceNetRecvfrom(s: cint, buf: pointer, n: csize_t, flags: cint,
                    `from`: pointer, fromlen: ptr uint32): clong {.importc, header: "<psp2/net/net.h>".}
proc sceNetGetsockname(s: cint, name: pointer, namelen: ptr uint32): cint
  {.importc, header: "<psp2/net/net.h>".}
proc sceNetInetNtop(af: cint, src: pointer, dst: cstring, size: uint32): cstring
  {.importc, header: "<psp2/net/net.h>".}

proc vitaBind*(fd: cint, port: uint16): bool =
  ## Server only (specific port). Bind INADDR_ANY:port. A client (port 0) must
  ## NOT call this — sendto auto-binds, mirroring the 3DS client path.
  var sa: SceNetSockaddrIn
  sa.sin_len = sizeof(sa).uint8
  sa.sin_family = SCE_NET_AF_INET.uint8
  sa.sin_port = sceNetHtons(port)
  sa.sin_addr.s_addr = 0           # INADDR_ANY — sceNet accepts it (unlike 3DS SOCU)
  result = sceNetBind(fd, addr sa, sizeof(sa).uint32) == 0

proc rawSendVita*(fd: cint, host: string, port: uint16, data: string) =
  if data.len == 0: return
  var sa: SceNetSockaddrIn
  if not makeAddr(host, port, sa): return     # not a dotted-quad; no DNS here
  discard sceNetSendto(fd, unsafeAddr data[0], data.len.csize_t, 0,
                       addr sa, sizeof(sa).uint32)

proc recvFromVita*(fd: cint, buf: var string, maxLen: int,
                   host: var string, port: var uint16): int =
  ## Mirror recvFrom3ds: negative return == nothing to read (EWOULDBLOCK) -> caller breaks.
  if buf.len < maxLen: buf.setLen(maxLen)
  var sa: SceNetSockaddrIn
  var salen = sizeof(sa).uint32
  let n = sceNetRecvfrom(fd, addr buf[0], maxLen.csize_t, 0, addr sa, addr salen)
  if n < 0: return n.int
  buf.setLen(n.int)
  var ipbuf = newString(16)
  discard sceNetInetNtop(SCE_NET_AF_INET, addr sa.sin_addr, ipbuf.cstring, 16)
  host = $ipbuf.cstring
  port = sceNetHtons(sa.sin_port)   # htons is its own inverse for the 16-bit swap
  result = n.int
```

> **`INADDR_ANY` divergence from 3DS.** On 3DS, SOCU rejects `bind(INADDR_ANY)` so
> `bindAny3ds` binds `gethostid()` (the device IP). `sceNet` **accepts**
> `INADDR_ANY` (`s_addr = 0`), so `vitaBind` is simpler — but confirm on hardware;
> if a Vita server ever rejects it, fall back to the device IP via
> `sceNetCtlInetGetInfo` (`SCE_NETCTL_INFO_GET_IP_ADDRESS`). For *this plan's*
> definition of done the Vita is the **client** (port 0, no bind), so `vitaBind`
> is on the lower-risk path — but keep it correct for the server-on-Vita case.

## Recv-side host formatting is a non-issue (same as 3DS)

netty matches inbound packets by `connId` (`getConn`), **not** by the
source-address string, so `host` from `recvFromVita` is informational only. If
`sceNetInetNtop` proves fiddly, returning the raw `s_addr` as a synthetic string is
acceptable — the protocol does not depend on it. Confirm `sceNetInetNtop` exists in
`net.h` during the spike (it's part of the inet helper set alongside `sceNetInetPton`);
if absent, format the dotted quad from the four `s_addr` bytes by hand.

## Path-A collapse

If §01 proves Path A (BSD layer links and runs), **none of these branches are
needed** — Nim's `bindAddr`/`sendTo`/`recvFrom` work as on desktop, with the only
caveat being the numeric-host expectation (netty already passes numeric IPs).
Keep the `vitanet.nim` address builder behind the same Path-B `when` and delete it
if A wins. Plan for B.
