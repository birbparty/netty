# 3DS verification gate

Closes the cross-compile loop for netty's Nintendo 3DS support (devkitARM,
`--os:linux` + newlib, libctru). Two bars — see
`.agents/plans/3ds-support/07-testing-validation.md`.

## Bar 1 — compile + link gate (automatable)

```sh
scripts/build_3ds.sh verify/ds3/spike.nim        # the socket-layer spike
scripts/build_3ds.sh examples/client_3ds.nim     # the real client
```

PASS = each exits 0 and produces a `.3dsx`. On a host without devkitARM /
`3dsxtool` the script skips and exits 0 (safe in CI). Findings recorded in
`SPIKE-RESULTS.md`. The desktop suite must also stay green: `nimble test`.

### Toolchain install (if absent)

```sh
# devkitPro pacman, then:
dkp-pacman -S 3ds-dev      # devkitARM + libctru + 3dsxtool, into /opt/devkitpro
```

## Bar 2 — the converse (manual, on hardware)

Citra/Azahar do **not** emulate the SOC service, so the round-trip must be run on
a real 3DS on the same WiFi/subnet as this machine.

1. **Host:** find the LAN IP — `ipconfig getifaddr en0` (macOS).
2. Edit `examples/client_3ds.nim` → set `ServerIp` to that IP. Rebuild:
   `scripts/build_3ds.sh examples/client_3ds.nim`.
3. **Host:** run the server, bound to all interfaces:
   `nim c -r examples/server_lan.nim`
4. Allow inbound UDP on port 1999 through the host firewall to the server binary.
5. Copy `client_3ds.3dsx` to the 3DS SD card (or `3dslink client_3ds.3dsx`) and
   launch it from the Homebrew Launcher.

**PASS** when the 3DS top screen shows `REPLY: you said:hi` **and** the host
console logs `GOT: hi from <3ds-ip>`. Record the result in
`.agents/plans/3ds-support/RESULTS.md`.

### First on-device checks (highest-risk, zero coverage today)

The ds3 FFI paths have never executed. In priority order, the runtime behaviours
to confirm first (these cannot be proven by the build or the desktop-LAN test):

1. **Non-blocking recv.** netty's poll loop relies on `recvFrom3ds` returning a
   negative value immediately when no datagram is waiting (`setBlocking(false)` →
   libctru `fcntl(F_SETFL,O_NONBLOCK)`). If SOCU doesn't honour it, `readParts`
   hangs on the first tick. Symptom: client freezes after "sent 'hi'".
2. **WiFi bring-up is best-effort.** `soc3dsInit` waits ~5s for
   `ACU_GetWifiStatus > 0` then proceeds regardless. If the device wasn't
   associated, `socInit` may still succeed and all I/O silently goes nowhere
   (no error, just no reply). Confirm WiFi is connected before launching.

## Files here

- `spike.nim` — minimal, headless: drives `newReactor`/`connect`/`send`/`tick`
  so a clean build proves the socket FFI + netty compile and link on 3DS.
- `SPIKE-RESULTS.md` — the Bar 1 findings (what broke, how it was fixed).
