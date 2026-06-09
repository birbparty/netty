# §08 — Task graph (beads)

Suggested `bd` breakdown. Dependencies enforce the gating order from §00: the
socket spike blocks everything; net bring-up + host-resolution feed the example;
config/build feed the verify gate; the converse is last and is bar-tiered
(Vita3K → hardware). `CHILD` is blocked until `PARENT` closes
(`bd dep add CHILD PARENT`). Create these at execution time, not now.

```bash
# --- Spike (gating) ---
SPIKE=$(bd create "Vita socket-layer spike: compile+link netty vs VitaSDK; pick Path A/B" \
  -d "Per .agents/plans/vita-support/01. Build verify/vita/spike.nim with TWO probes mirroring src/netty.nim socket sites: (A) Nim net/nativesockets BSD calls, (B) sceNet FFI (sceNetSocket/Bind/Sendto/Recvfrom + SceNetSockaddrIn via sceNetInetPton/Htons). The LINK step is the A/B discriminator, not compile. Output verify/vita/SPIKE-RESULTS.md: A/B verdict + link evidence, exact compile fixups (Vita analogue of -DAF_UNIX=1) as --passC, authoritative trimmed --passL Sce*_stub list, whether -lrt is injected (librt stub?), whether setBlocking links on A. Compile+link only; runtime is hardware-gated." \
  -p 0 -l analysis -t task --silent)

# --- Net bring-up + socket creation + vitanet FFI ---
NET=$(bd create "Add Vita net bring-up + sceNetSocket creation + vitanet.nim FFI" \
  -d "Per 02. New src/netty/vitanet.nim (parallel to ctru3ds.nim): sceSysmoduleLoadModule(NET) + sceNetInit(malloc 1MiB pool) + sceNetCtlInit + bounded sceNetCtlInetGetState poll; teardown via addExitProc (CtlTerm/Term/Unload). ensureNet() once-guarded. REQUIRED for both paths (BSD layer still needs sceNetInit). Reactor: 3-way when ds3/vita/else at src/netty.nim newReactor (~495); create fd via sceNetSocket, wrap with newSocket(fd,...). Non-blocking via sceNetSetsockopt(SOL_SOCKET, SO_NBIO, 1) NOT fcntl. Import SceNetInitParam by name." \
  -p 0 -l impl -t feature --silent)

# --- Host resolution / address build (bind + send + recv) ---
HOST=$(bd create "Vita numeric address build: SceNetSockaddrIn bind+send+recv" \
  -d "Per 03. CRITICAL: SceNetSockaddrIn is NOT BSD sockaddr_in (1-byte sin_family, has sin_len + sin_vport) -- import by NAME, do not reuse ctru3ds SockAddrIn. makeAddr via sceNetInetPton(SCE_NET_AF_INET)/sceNetHtons. Add elif defined(vita) branches at FOUR sites: newReactor bind ~518 (vitaBind; client port 0 skips bind, sendto auto-binds; sceNet ACCEPTS INADDR_ANY unlike 3DS), rawSend ~454 (rawSendVita), sendMagic ~199 (rawSendVita -- separate site, backs disconnect/punchThrough), readParts recv ~284 (recvFromVita, negative return -> break), getLocalAddr port ~525 (localPortVita). Recv host string is informational (netty matches by connId)." \
  -p 0 -l impl -t feature --silent)

# --- Cross-compile config ---
CFG=$(bd create "Add @if vita: block to nim.cfg (-Wl,-q, -d:release, librt stub)" \
  -d "Per 04. Add @if vita: block beside @if ds3:. cpu arm/os linux/mm arc/threads off/useMalloc/nimAllocPagesViaMalloc/noSignalHandler + VitaSDK toolchain paths + passC include + spike compile fixups. -Wl,-q MANDATORY (reloc data-abort on hardware otherwise; Vita3K hides it). libc-before-Sce* in --start-group; finalize --passL from spike. NO --opt:none (that was a devkitARM workaround; Vita uses -d:release). libdl real in SDK (no stub); librt stub (-L.) only if spike shows -lrt; empty archive, must NOT shadow clock_gettime. Verify desktop nim check + nimble test still green + 3DS path untouched." \
  -p 1 -l impl -t task --silent)

# --- Build script ---
BUILD=$(bd create "Add scripts/build_vita.sh (graceful no-op + .vpk packaging)" \
  -d "Per 05. Graceful no-op exit 0 if VitaSDK absent (CI-safe, like build_3ds.sh). No cfg copy (single nim.cfg @if vita). Conditional empty librt.a stub (trap-clean). nim c -d:vita -d:release. Package: vita-elf-create (the -Wl,-q gate) -> vita-make-fself -> vita-mksfoex (TITLE_ID=NETY00001) -> stage eboot.bin + sce_sys/param.sfo -> zip client_vita.vpk. Default target examples/client_vita.nim." \
  -p 1 -l impl -t task --silent)

# --- Example client + on-screen shell ---
CLI=$(bd create "Add examples/client_vita.nim (Vita converse exerciser, psvDebugScreen)" \
  -d "Per 06. when not defined(vita) error guard + PRIMARY ACCEPTANCE header. import netty; newReactor() (client port 0), connect(ServerIp,1999), send 'hi', frame loop tick()+print REPLY (expect 'you said:hi'). On-screen via psvDebugScreen vendored from \$VITASDK/share/.../samples/common (pinned recipe: vita_debugscreen.c shim {.compile.} + bare {.importc.} no header, varargs on printf). Frame pace sceDisplayWaitVblankStart; exit on START via sceCtrlPeekBufferPositive+SCE_CTRL_START -> sceKernelExitProcess. Display/ctrl/exit FFI example-local (not netty core). Per-example client_vita.nim.cfg for -lSceDisplay/Ctrl/Processmgr/Iofilemgr stubs. Optional ux0:data/netty_vita_smoke.txt marker. nim check -d:vita clean without VitaSDK." \
  -p 1 -l impl -t feature --silent)

# --- Verify gate + docs + gitignore ---
GATE=$(bd create "Wire verify/vita gate + README + .gitignore" \
  -d "Per 06/07. verify/vita/{spike.nim,SPIKE-RESULTS.md,README.md}. Gate = scripts/build_vita.sh examples/client_vita.nim exits 0 + produces client_vita.vpk + vita-elf-create succeeded. README: vdpm/vitasdk install, server steps, Vita3K + hardware run, firewall/LAN notes, PASS criteria. .gitignore: examples/*.velf, eboot.bin, param.sfo, *.vpk, reserved librt.a (NO libdl.a -- SDK ships real one)." \
  -p 1 -l testing -t task --silent)

# --- Converse: Vita3K then hardware (the validation) ---
CONV=$(bd create "Validate Vita<->host netty converse: Vita3K then physical Vita" \
  -d "Per 07 Bars 2-3. Run server_lan on this machine (0.0.0.0:1999, firewall allow UDP). Bar 2: load client_vita.vpk in Vita3K (host net) -- PASS = screen 'REPLY: you said:hi' AND server 'GOT: hi from <ip>'; Vita3K net unproven + hides -Wl,-q reloc bug, so corroboration only. Bar 3 (DEFINITION OF DONE): install vpk on homebrew Vita (HENkaku), run, confirm converse by hand; retires reloc risk + confirms real sceNet + clock advances under sustained traffic. FTP hot-swap eboot.bin (verify SHA256). Record .agents/plans/vita-support/RESULTS.md (only after runs)." \
  -p 0 -l testing -t task --silent)

# --- Dependencies (child blocked until parent closes) ---
bd dep add $NET   $SPIKE
bd dep add $HOST  $SPIKE
bd dep add $CFG   $SPIKE
bd dep add $BUILD $CFG
bd dep add $CLI   $NET
bd dep add $CLI   $HOST
bd dep add $GATE  $BUILD
bd dep add $GATE  $CLI
bd dep add $CONV  $GATE
```

## Critical path

`SPIKE → CFG → BUILD → GATE → CONV` (with `NET`/`HOST` feeding `CLI → GATE`).
The spike is the single upstream gate (it also picks Path A vs B, which can shrink
`NET`/`HOST` if A wins); the hardware converse is the single downstream proof.
The server (`server_lan.nim`) is reused unchanged from the 3DS work — no task.

## Effort shape

- **Largest unknowns:** `SPIKE` (A/B verdict + whatever the link surfaces),
  `HOST` (the `SceNetSockaddrIn` layout trap is the subtle silent-corruption bug),
  `CONV` (Vita3K net + hardware + firewall logistics; clock-advance confirmation).
- **Mechanical copy-jobs:** `CFG`, `BUILD` (raylib-nim-multiplatform patterns),
  `CLI` on-screen shell (inputty `psvDebugScreen` recipe).
- **If the spike picks Path A**, `NET` shrinks to just `ensureNet()` and `HOST`
  largely disappears (Nim's BSD calls work) — but plan for Path B.
- Keep PSP / a shared console-socket interface out of this graph — future plan only.
