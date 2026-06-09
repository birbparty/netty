# §01 — Socket-layer spike (GATING)

This is the first and most important step. **Do not write config files and hope
Nim's `net`/`nativesockets` works against libctru — prove it.** The output of
this spike determines the shape of §02 and §03. Treat it as a discovery task with
a written findings list, not a milestone you assume passes.

## Why this is the crux

netty leans on the Nim stdlib `net`/`nativesockets` abstractions, which on a
posix target lower to `socket()`, `bind()`, `sendto()`, `recvfrom()`,
`fcntl()`, and `getaddrinfo()`. On 3DS those symbols are provided by libctru's
newlib + SOC service — but only *after* `socInit()`, and libctru's
implementations differ from glibc's in subtle, runtime-only ways. A clean
compile proves nothing about runtime. This spike separates "links" from "works".

## Step 1 — minimal link spike (no netty yet)

Write a throwaway `verify/ds3/spike.nim` that imports the same stdlib modules
netty does and performs the same socket calls, with **no** netty dependency:

```nim
import nativesockets, net
# mirror src/netty.nim:463-473
let s = newSocket(Domain.AF_INET, SockType.SOCK_DGRAM, Protocol.IPPROTO_UDP,
                  buffered = false)
s.getFd().setBlocking(false)
s.bindAddr(Port(0), "0.0.0.0")
let (_, p) = s.getLocalAddr()
s.sendTo("10.0.0.1", Port(1999), "ping")   # numeric IP on purpose
var buf = newString(64)
var host: string
var port: Port
discard s.recvFrom(buf, 64, host, port)
```

Compile it with the §04 flags (or, before §04 exists, an inline command using the
confirmed paths):

```bash
DKP=/opt/devkitpro
nim c --os:linux --cpu:arm --mm:arc \
  -d:useMalloc -d:nimAllocPagesViaMalloc -d:noSignalHandler --threads:off \
  --cc:gcc \
  --arm.linux.gcc.path:"$DKP/devkitARM/bin" \
  --arm.linux.gcc.exe:"arm-none-eabi-gcc" \
  --arm.linux.gcc.linkerexe:"arm-none-eabi-gcc" \
  --passC:"-specs=3dsx.specs -march=armv6k -mtune=mpcore -mfloat-abi=hard -mtp=soft -I$DKP/libctru/include" \
  --passL:"-specs=3dsx.specs -march=armv6k -mfloat-abi=hard -L$DKP/libctru/lib -lctru -lm -L." \
  -d:ds3 verify/ds3/spike.nim
```

(Create the `libdl.a`/`librt.a` stubs from §04 first if the link complains.)

## What to record (the findings list)

For each item, write down PASS / FAIL + the exact compiler/linker message:

0. **`SOCK_CLOEXEC` compile failure (expected — confirmed).** Nim's
   `createNativeSocket` does `sockType or SOCK_CLOEXEC` on the arm/linux
   (`posix_other`) branch, but libctru's `sys/socket.h` does **not** define
   `SOCK_CLOEXEC` → undeclared-identifier C error. The spike's `newSocket(...)`
   call **will fail to compile** as written. Record the exact error, then prove
   the §02 fix (direct libctru `socket()` FFI fd, or `--passC:"-DSOCK_CLOEXEC=0"`)
   makes it compile.
1. **Does `net`/`nativesockets` otherwise compile** under `--os:linux --cpu:arm`
   with the libctru include path? (Nim may reference glibc-only struct fields.)
2. **Undefined symbols at link** — enumerate every one. Likely candidates:
   - `dlopen`/`dlclose` → covered by `libdl.a` stub (§04).
   - `clock_gettime`/`clock_*` → **real** in libctru `syscalls.c` (not the stub);
     confirm they resolve there, not to an empty `librt.a` (which is needed only
     to satisfy the injected `-lrt` flag — §04).
   - `gethostbyname`/`getaddrinfo`/`freeaddrinfo` → present in libctru netdb.h.
   - `if_nametoindex`, `getifaddrs`, `poll`/`epoll` — flag if netty/net pulls these.
3. **`setBlocking` path** — confirm Nim emits `fcntl(F_GETFL/F_SETFL, O_NONBLOCK)`
   (newlib has these; the official devkitPro example uses exactly this) — expected
   to work as-is, no shim.
4. **`getLocalAddr`** — relies on `getsockname` (not `getaddrinfo`); confirm it links.
5. Repeat with `import netty` instead of raw sockets, to catch anything netty's
   other imports (`flatty/binny`, `hashes`, `random`, `strformat`, `times`, `os`)
   drag in that newlib can't satisfy.
6. **`bindAddr` resolver reachability.** The spike's `bindAddr(Port(0),"0.0.0.0")`
   exercises Nim's `bindAddr`, which **always** calls `getAddrInfo` — this is the
   constructor-time resolver risk (§03). On hardware, confirm whether it succeeds
   or whether the §03 raw-`bind` bypass is required (off-hardware it can only be
   link-checked).

## Decision outputs this spike must produce

- The **exact** `--passL` library list + ordering that links cleanly (feeds §04).
- The **set of stub archives** actually required (libdl + librt expected) (feeds §04).
- Confirmation that the §02 direct-`socket()` fd creation compiles and the
  `SOCK_CLOEXEC`/protocol-0 issues are resolved (feeds §02).
- Whether `net`'s internal `getAddrInfo` (on bind and on every send) is reachable
  and worth trusting, or whether we branch to the numeric path now (feeds §03).
  Note: the *runtime* behaviour of `getaddrinfo` is **only** testable on hardware.

## Harness: graceful-no-op gate

Wrap the spike build in the same "skip = PASS if toolchain absent" guard the
reference repos use (configy `scripts/build_3ds.sh`), so it can live in CI on a
host without devkitARM:

```bash
if [[ ! -x "$DKP/devkitARM/bin/arm-none-eabi-gcc" ]] || ! command -v 3dsxtool >/dev/null; then
  echo "[spike] devkitARM/3dsxtool absent — skipping (PASS for scope)"; exit 0
fi
```

On *this* machine the toolchain is present, so the spike runs for real.

## Exit condition

A written findings file (`verify/ds3/SPIKE-RESULTS.md`) listing every symbol that
broke and how it was resolved, plus a `spike.nim` that compiles to an ELF and
links to a `.3dsx`. Only then proceed to §02. If a symbol can't be resolved at
link, that is a blocking finding — surface it; do not paper over it with a stub
that will crash at runtime (a stub satisfies the linker but `dlopen` etc. will
fault if actually called).
