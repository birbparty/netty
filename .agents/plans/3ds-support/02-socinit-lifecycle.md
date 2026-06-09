# §02 — socInit lifecycle + ctru FFI shim

On 3DS, **every** socket call (`socket`, `bind`, `sendto`, `recvfrom`, …) fails
until the SOC service is initialised with `socInit`. netty's reliability loop
makes those calls deep inside `rawSend`/`readParts`, so the init must happen
**before the first `newReactor` socket is created** and teardown on shutdown.

## The libctru contract (confirmed from headers)

From `/opt/devkitpro/libctru/include/3ds/services/soc.h`:

```c
Result socInit(u32 *context_addr, u32 context_size);
Result socExit(void);
```

Requirements (libctru convention, well-established):
- `context_addr` must be **`memalign`-ed to `0x1000`** (page-aligned).
- `context_size` must be a **multiple of `0x1000`**; ~`0x100000` (1 MiB) is the
  conventional buffer size for general use.
- The buffer must stay alive for the lifetime of socket use (don't free it before
  `socExit`).
- `socInit` returns a `Result` (`0` == success). Check it.

## Decision: the reactor owns socInit (recommended)

Unlike configy's smoke test, where the *app* owns `gfxInitDefault`, socInit is
**networking-specific** and netty is the networking layer. Putting it in the
reactor means 3DS users get working sockets without boilerplate, matching netty's
"just call `newReactor`" API.

Design:
- A module-level guard so init runs **once** even with multiple reactors
  (netty supports many reactors in one process — see `tests/tests.nim` 100-client
  test). Use a plain `var socInited = false` global; netty is `--threads:off` on
  3DS so no threadvar needed.
- Init lazily inside `newReactor(address: Address)` (`src/netty.nim:455`), guarded
  by `when defined(ds3)`, **before** the socket fd is created at line 463.
- **Network availability first.** Before `socInit`, bring up the AC (network)
  service and confirm WiFi is associated — otherwise `socInit`/sockets can fail or
  silently move no bytes. The Homebrew Launcher usually leaves an AC session up
  (so the basic devkitPro example skips `acInit`), but that is environment-
  dependent and fragile. Do `acInit()` → poll `ACU_GetWifiStatus()` until `> 0`
  (with a timeout) → `socInit()`. Document the launcher-session dependency as the
  fallback if `acInit` proves unnecessary on the target loader.
- Teardown: netty has no global shutdown hook. Options (pick in implementation):
  1. Register cleanup via `addExitProc` (newlib `atexit`) at init time — cleanest,
     no API change. The official example uses `atexit(socShutdown)`, and a `.3dsx`
     returns from `main` on KEY_START so exit procs run. Verify under libctru.
  2. Add an optional `close*(reactor)` proc that tears down when the last reactor
     closes. More explicit but adds API surface.
  - Leaning: option 1 (`addExitProc`), fall back to 2 if atexit is unreliable.

Sketch (in `src/netty.nim`):

```nim
when defined(ds3):
  import netty/ctru3ds

  var socInited = false
  proc ensureSoc() =
    if not socInited:
      if soc3dsInit():           # acInit + WiFi-status poll + socInit (aligned buf)
        socInited = true
        addExitProc(proc() = soc3dsExit())   # socExit + acExit
      else:
        raise newException(OSError, "netty: 3DS network bring-up failed (ac/soc)")
```

Then in `newReactor(address: Address)`, before the socket is created (line 463):

```nim
when defined(ds3):
  ensureSoc()
```

## Socket-fd creation: bypass Nim's `createNativeSocket` (REQUIRED)

netty calls `newSocket(Domain.AF_INET, SockType.SOCK_DGRAM, Protocol.IPPROTO_UDP,
buffered=false)` (`src/netty.nim:463-468`). On 3DS this is **broken twice**:

1. **Compile error:** Nim's `createNativeSocket` ORs in `SOCK_CLOEXEC`
   (`nativesockets.nim`), which libctru's `sys/socket.h` does not define →
   undeclared-identifier C error.
2. **Runtime rejection:** SOCU rejects a nonzero protocol — the canonical working
   call is `socket(AF_INET, SOCK_DGRAM, 0)` (libctru issue #250; the official
   devkitPro example passes `IPPROTO_IP == 0`). netty passes `IPPROTO_UDP (17)`.

Fix: under `when defined(ds3)`, create the fd directly via a libctru `socket()`
FFI call with protocol `0`, then wrap it with Nim's `newSocket(fd: SocketHandle,
...)` overload so the rest of netty's socket usage is unchanged:

```nim
when defined(ds3):
  let fd = c_socket(AF_INET.cint, SOCK_DGRAM.cint, 0.cint)   # protocol 0!
  if fd < 0: raise newException(OSError, "netty: socket() failed on 3DS")
  result.socket = newSocket(fd.SocketHandle, Domain.AF_INET,
                            SockType.SOCK_DGRAM, Protocol.IPPROTO_UDP,
                            buffered = false)
else:
  result.socket = newSocket(Domain.AF_INET, SockType.SOCK_DGRAM,
                            Protocol.IPPROTO_UDP, buffered = false)
```

(`c_socket` is `{.importc:"socket", header:"<sys/socket.h>".}`.) A lighter
alternative to try in the §01 spike is `--passC:"-DSOCK_CLOEXEC=0"`, but that
does **not** fix the protocol-17 rejection — prefer the direct-`socket()` path,
which fixes both.

## The ctru FFI shim — `src/netty/ctru3ds.nim` (new)

Hand-rolled, scoped, `{.importc, header: "<3ds.h>".}` — mirrors configy's
`verify/ds3/ctru.nim`. Keep it minimal: just what netty's runtime + the example
need. **No nimble `ctru` package dependency** — the reference repos all hand-roll.

```nim
## Minimal libctru FFI for netty's 3DS socket bootstrap + example loop.
{.passC: "-I/opt/devkitpro/libctru/include".}

# --- AC service (network availability) ---
proc acInit(): int32 {.importc, header: "<3ds.h>".}
proc acExit(): int32 {.importc, header: "<3ds.h>".}
proc ACU_GetWifiStatus(status: ptr uint32): int32 {.importc, header: "<3ds.h>".}

# --- SOC service (sockets) ---
proc socInit(context_addr: ptr uint32, context_size: uint32): int32
  {.importc, header: "<3ds.h>".}
proc socExit(): int32 {.importc, header: "<3ds.h>".}

# Raw socket() so we can pass protocol 0 and dodge SOCK_CLOEXEC (see above).
proc c_socket*(domain, typ, protocol: cint): cint
  {.importc: "socket", header: "<sys/socket.h>".}

# memalign for the page-aligned SOC buffer
proc memalign(align: csize_t, size: csize_t): pointer
  {.importc, header: "<malloc.h>".}

const
  SocAlign = 0x1000'u
  SocBufferSize = 0x100000'u32   # 1 MiB, multiple of 0x1000

var socBuf: ptr uint32

proc soc3dsInit*(): bool =
  if acInit() != 0: return false
  # Wait (bounded) for WiFi association before sockets will work.
  var status: uint32 = 0
  for _ in 0 ..< 200:                       # ~ a few seconds, then give up
    if ACU_GetWifiStatus(addr status) == 0 and status > 0: break
  if status == 0: return false
  socBuf = cast[ptr uint32](memalign(SocAlign.csize_t, SocBufferSize.csize_t))
  if socBuf == nil: return false
  result = socInit(socBuf, SocBufferSize) == 0

proc soc3dsExit*() =
  discard socExit()
  discard acExit()
  # SOC buffer intentionally not freed; process is exiting.
```

(The exact `acInit`/`ACU_GetWifiStatus` shape is from libctru `services/ac.h` —
confirm signatures against the installed header when implementing; the poll/
timeout values are starting points to tune on hardware.)

The example (§06) additionally needs `gfxInitDefault`, `consoleInit`,
`aptMainLoop`, `hidScanInput`, `hidKeysDown`, `gfxFlushBuffers`, `gfxSwapBuffers`,
`gspWaitForVBlank`, `gfxExit`, `KEY_START` — copy those declarations verbatim
from configy `verify/ds3/ctru.nim`. They belong in the example's own FFI (or this
shim), not in netty's core path, so a headless 3DS user isn't forced to init gfx.

## setBlocking shim (only if §01 says so)

If the spike shows Nim's `setBlocking(false)` doesn't lower cleanly to a
libctru-honoured `fcntl`, add a `when defined(ds3)` branch that calls
`fcntl(fd, F_SETFL, O_NONBLOCK)` directly via FFI, replacing the
`result.socket.getFd().setBlocking(false)` line (`src/netty.nim:469`). The newlib
headers confirm `O_NONBLOCK`/`F_GETFL`/`F_SETFL` exist, so this is a safe
fallback. Default expectation: stdlib path works, no shim needed.

## Timing/RNG note (verified — confirm on hardware only)

`getMonoTime().ticks` (line 458, RNG seed) and `epochTime()` (line 394, the tick
clock driving ACK/resend at `ackTime=0.25s` and `connTimeout=10s`) come from
`std/monotimes`/`times` → `clock_gettime`/`gettimeofday`. **libctru implements
these for real** in `libctru/source/system/syscalls.c` (`gettimeofday` via
`osGetTime`, `clock_gettime(CLOCK_MONOTONIC)` via `svcGetSystemTick`,
`CLOCK_REALTIME` via `osGetTime`), so they return advancing values — no
`svcGetSystemTick` time-source shim is needed. The only residual risk is the
empty `librt.a` stub (§04) *shadowing* the real `clock_gettime`; §04 must ensure
the stub only satisfies the injected `-lrt` flag and does not override libctru's
implementation. Confirm advancing `reactor.time` values on hardware; do not
re-engineer the clock pre-emptively.
