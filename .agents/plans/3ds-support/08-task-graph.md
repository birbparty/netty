# §08 — Task graph (beads)

Suggested `bd` breakdown. Dependencies enforce the gating order from §00: the
socket spike blocks everything; config/build block the verify gate; the converse
is last and needs hardware. `CHILD` is blocked until `PARENT` closes
(`bd dep add CHILD PARENT`).

```bash
# --- Spike (gating) ---
SPIKE=$(bd create "3DS socket-layer spike: compile+link netty vs libctru" \
  -d "Per .agents/plans/3ds-support/01. Build verify/ds3/spike.nim mirroring src/netty.nim:463-477 socket calls against devkitARM+libctru. Enumerate every undefined symbol and how resolved. Confirm setBlocking(fcntl/O_NONBLOCK) and clock_gettime resolve to REAL impls not stubs. Output: verify/ds3/SPIKE-RESULTS.md + authoritative --passL list + required stub set." \
  -p 0 -l analysis -t task --silent)

# --- Network bring-up + socket-fd creation + FFI shim ---
SOC=$(bd create "Add 3DS network bring-up + socket-fd creation + ctru3ds FFI" \
  -d "Per 02. New src/netty/ctru3ds.nim: acInit + ACU_GetWifiStatus poll + socInit(memalign 0x1000,1MiB)/socExit/acExit wrappers; c_socket FFI. Reactor lazy ensureSoc() under when defined(ds3) before fd creation (src/netty.nim:463), once-guarded, teardown via addExitProc. CRITICAL: create the fd via direct libctru socket(AF_INET,SOCK_DGRAM,0) — protocol 0 (SOCU rejects IPPROTO_UDP, issue #250) — and wrap with newSocket(fd,...), bypassing Nim createNativeSocket which ORs SOCK_CLOEXEC (undefined in libctru -> compile error). setBlocking(fcntl) confirmed OK, no shim." \
  -p 0 -l impl -t feature --silent)

# --- Host resolution bypass (bind + send) ---
HOST=$(bd create "3DS numeric-IP bind+send bypass (avoid getAddrInfo)" \
  -d "Per 03. when defined(ds3): replace socket.bindAddr (src/netty.nim:470, which ALWAYS calls getAddrInfo even for 0.0.0.0) with raw bind(INADDR_ANY) via inet_aton/sockaddr_in; branch rawSend (line 190) to raw sendto. Also branch or disable sendMagic (line 422, used by disconnect/punchThrough, unguarded sendTo). NO recv-side change: netty matches by connId (getConn line 119/313), not source-addr string — the earlier u32-compare concern was wrong." \
  -p 0 -l impl -t feature --silent)

# --- Cross-compile config ---
CFG=$(bd create "Add root nim.cfg with --path:src and @if ds3 block" \
  -d "Per 04. configy single-file style. --path:src for LSP; @if ds3: cpu arm/os linux/mm arc/useMalloc/nimAllocPagesViaMalloc/noSignalHandler/threads off + devkitARM toolchain + libctru passC/passL. Finalize --passL from spike output. Both libdl.a AND librt.a stubs REQUIRED (-ldl and -lrt injected via os/times). Verify nimble test still green + nim check exits 0." \
  -p 1 -l impl -t task --silent)

# --- Build script ---
BUILD=$(bd create "Add scripts/build_3ds.sh (graceful no-op + 3dsxtool)" \
  -d "Per 05. configy-minimal: DEVKITPRO env, skip-exit-0 if toolchain absent, libdl.a + librt.a stubs (trap-clean), nim c -d:ds3 -d:release --opt:none (--opt:none deliberate: -Os miscompiles), 3dsxtool to .3dsx. No cfg copy (single nim.cfg). Default target examples/client_3ds.nim." \
  -p 1 -l impl -t task --silent)

# --- Examples ---
SRV=$(bd create "Add examples/server_lan.nim bound to 0.0.0.0" \
  -d "Per 06. Like examples/server.nim but newReactor(\"0.0.0.0\",1999) so a 3DS on WiFi can reach it; echo 'you said:'&data; log newConnections + GOT lines." \
  -p 1 -l impl -t feature --silent)

CLI=$(bd create "Add examples/client_3ds.nim (3DS converse exerciser)" \
  -d "Per 06. gfxInitDefault+consoleInit shell, newReactor(), connect(ServerIp,1999), send 'hi', print REPLY (expect 'you said:hi') in aptMainLoop, exit on START. ServerIp = this machine LAN IP." \
  -p 1 -l impl -t feature --silent)

# --- Verify gate + docs ---
GATE=$(bd create "Wire verify/ds3 compile gate + README" \
  -d "Per 06/07. verify/ds3/{spike.nim,SPIKE-RESULTS.md,README.md}. Gate = scripts/build_3ds.sh examples/client_3ds.nim exits 0 + produces client_3ds.3dsx. README: dkp-pacman -S 3ds-dev, server steps, firewall/LAN notes, PASS criteria." \
  -p 1 -l testing -t task --silent)

# --- Hardware converse (the validation) ---
CONV=$(bd create "Validate 3DS<->host netty converse on hardware" \
  -d "Per 07 Bar 2. Run server_lan on this machine (LAN IP, firewall allow UDP). Launch client_3ds.3dsx on 3DS same WiFi. PASS = top screen 'REPLY: you said:hi' AND server logs 'GOT: hi from <3ds-ip>'. Then large-message + sustained ping-pong robustness. NOT emulator (no SOC service). Record .agents/plans/3ds-support/RESULTS.md." \
  -p 0 -l testing -t task --silent)

# --- Dependencies (child blocked until parent closes) ---
bd dep add $SOC   $SPIKE
bd dep add $HOST  $SPIKE
bd dep add $CFG   $SPIKE
bd dep add $BUILD $CFG
bd dep add $CLI   $SOC
bd dep add $CLI   $HOST
bd dep add $GATE  $BUILD
bd dep add $GATE  $CLI
bd dep add $CONV  $GATE
bd dep add $CONV  $SRV
```

## Critical path

`SPIKE → CFG → BUILD → GATE → CONV` (with `SOC`/`HOST` feeding `CLI → GATE`).
The spike is the single upstream gate; the hardware converse is the single
downstream proof. `SRV` is independent and can be done any time before `CONV`.

## Effort shape

- **Largest unknowns:** `SPIKE` (could surface anything), `HOST` (recv-side string
  matching is the subtle bug), `CONV` (hardware + firewall logistics).
- **Mechanical copy-jobs:** `CFG`, `BUILD`, `SRV` (configy/raylib patterns).
- Keep `Vita` out of this graph — separate future plan if desired (§00 scope).
