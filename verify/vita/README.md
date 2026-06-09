# Vita verification gate

Closes the cross-compile loop for netty's Sony PS Vita support (VitaSDK,
`--os:linux` + newlib, `sceNet`). Three bars — see
`.agents/plans/vita-support/07-testing-validation.md`.

## Bar 1 — compile + link gate (automatable) — **PASSING**

```sh
nim c -d:vita -d:release verify/vita/spike_scenet.nim   # Path B sceNet FFI probe
scripts/build_vita.sh examples/client_vita.nim          # the real client -> .vpk
```

PASS = the build exits 0 and produces a `.vpk` (and `vita-elf-create` succeeded,
so the mandatory `-Wl,-q` relocations are present). On a host without VitaSDK the
build script skips and exits 0 (safe in CI). Findings recorded in
`SPIKE-RESULTS.md`. The desktop suite and the 3DS build must also stay green:
`nimble test` and `scripts/build_3ds.sh verify/ds3/spike.nim`.

### Toolchain install (if absent)

```sh
# VitaSDK (vdpm), then:
export VITASDK=/usr/local/vitasdk
export PATH="$VITASDK/bin:$PATH"
```

`arm-vita-eabi-gcc` + `vita-elf-create` / `vita-make-fself` / `vita-mksfoex` must
be on `PATH`. VitaSDK ships a real `libdl.a` (no stub needed) but **no `librt.a`**
— the build script creates an empty one (Nim injects `-lrt` for `--os:linux`).

## Bar 2 — Vita3K emulator converse (pre-check)

Unlike the 3DS's Azahar (no SOC service), **Vita3K has a network stack**, so the
converse *may* run in the emulator. Treat it as corroboration only: Vita3K loads
modules at the link base, so it **hides the `-Wl,-q` relocation bug** that only
real hardware exposes, and its `sceNet`-to-host-LAN bridging is unproven.

## Bar 3 — the converse on a physical PS Vita (definition of done)

1. **Host:** find the LAN IP — `ipconfig getifaddr en0` (macOS).
2. Set the target: either edit `DefaultIp` in `examples/client_vita.nim` and
   rebuild, or drop a line `ip` / `ip:port` in `ux0:data/netty_server.txt` on the
   Vita (read at startup, no rebuild needed).
3. **Host:** run the server, bound to all interfaces:
   `nim c -r examples/server_lan.nim`
4. Allow inbound UDP on port 1999 through the host firewall to the server binary.
5. Install `examples/client_vita.vpk` on a homebrew-enabled Vita (HENkaku/h-encore)
   via VitaShell and launch the bubble. (For fast iteration, overwrite
   `ux0:/app/NETY00001/eboot.bin` in place via VitaShell FTP and relaunch — verify
   the upload by SHA256 round-trip.)

**PASS** when the Vita screen shows `REPLY: you said:hi` **and** the host console
logs `GOT: hi from <vita-ip>`. Record the result in
`.agents/plans/vita-support/RESULTS.md`.

### First on-device checks (highest-risk, zero coverage today)

The Vita FFI paths have never executed. In priority order (cannot be proven by the
build or a desktop-LAN test):

1. **`sceNetInit` + link-up.** `vitaNetInit` loads the NET sysmodule, allocates a
   1 MiB pool, and polls `sceNetCtlInetGetState` ~5 s for `CONNECTED` then proceeds
   best-effort. If the Vita is not associated to WiFi, sockets silently move no
   bytes. Confirm WiFi is connected before launching.
2. **Non-blocking recv.** netty's poll loop relies on `recvFromVita` returning a
   negative value immediately when no datagram is waiting — set via
   `sceNetSetsockopt(SO_NBIO)`, **not** `fcntl` (the fd is a sceNet id, not a
   newlib fd). If it blocks, `readParts` hangs on the first tick. Symptom: the app
   freezes after "sent 'hi'".
3. **Clock advances.** `epochTime()`/`getMonoTime()` drive ACK/resend (0.25 s) and
   `connTimeout` (10 s). The empty `librt.a` stub must not shadow the real
   `clock_gettime`. Symptom: the connection times out at ~10 s despite live traffic.
4. **`-Wl,-q` relocations.** A clean launch on hardware (which relocates off the
   link base) is the proof; Vita3K cannot test this.

## Files here

- `spike_scenet.nim` — Path B probe: the `sceNet` FFI surface `src/netty/vitanet.nim`
  uses. A clean build proves the stub set + struct ABI link.
- `spike_bsd.nim` — Path A probe: `import netty` under `-d:vita` (the desktop
  socket path). Kept as the record of *why* Path A was rejected (it fails to
  compile: `nativesockets` references `SOCK_CLOEXEC`/`IPPROTO_RAW`/`IPPROTO_ICMPV6`).
- `SPIKE-RESULTS.md` — the Bar 1 findings (Path A/B verdict, what broke, how fixed).
