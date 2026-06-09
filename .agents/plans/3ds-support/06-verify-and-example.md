# §06 — Verify gate + the converse example

Two artifacts, mapped directly to the validation criterion: a **LAN-bound server**
that runs on this machine, and a **3DS client** that converses with it.

## A. The server (host-native) — `examples/server_lan.nim`

The existing `examples/server.nim` binds `127.0.0.1` (`newReactor("127.0.0.1",
1999)`). **A 3DS on WiFi cannot reach loopback.** The validation server must bind
the machine's LAN-reachable address:

```nim
import netty, os

# Bind all interfaces so a 3DS on the same WiFi can reach us.
var server = newReactor("0.0.0.0", 1999)
echo "netty server on ", server.address, " (reach me at <this-machine-LAN-IP>:1999)"
while true:
  server.tick()
  for conn in server.newConnections:
    echo "[new] ", conn.address
  for msg in server.messages:
    echo "GOT: ", msg.data, " from ", msg.conn.address
    server.send(msg.conn, "you said:" & msg.data)
  sleep(1)
```

Operator notes (put in the verify README):
- Find the LAN IP: `ipconfig getifaddr en0` (macOS, this machine) — that's the IP
  the 3DS connects to.
- **Firewall:** macOS must allow inbound UDP on the chosen port to the `nim`/built
  server binary. The first run may prompt; allow it. If using the application
  firewall, add the binary, or test with it momentarily off on a trusted LAN.
- Same WiFi network / subnet for both devices; client isolation (guest WiFi) will
  silently block it.

## B. The 3DS client — `examples/client_3ds.nim`

Mirrors `examples/client.nim` but: (1) targets the machine's LAN IP, (2) wraps the
loop in libctru's `aptMainLoop` + console so it runs as a `.3dsx` and shows
results on the top screen. socInit is handled inside `newReactor` (§02), so the
client code stays close to the desktop example.

```nim
import netty
import netty/ctru3ds   # gfx/apt/input FFI for the example shell (see §02)

const ServerIp = "192.168.1.50"   # <-- this machine's LAN IP; edit per run
const ServerPort = 1999

proc main() =
  gfxInitDefault()
  consoleInit(GFX_TOP, nil)
  echo "netty 3DS client -> ", ServerIp, ":", ServerPort

  var client = newReactor()            # ensureSoc() runs here under -d:ds3
  let c2s = client.connect(ServerIp, ServerPort)
  client.send(c2s, "hi")
  echo "sent 'hi', waiting for reply..."

  var got = false
  while aptMainLoop():
    hidScanInput()
    client.tick()
    for msg in client.messages:
      echo "REPLY: ", msg.data       # expect "you said:hi"
      got = true
    if (hidKeysDown() and KEY_START) != 0: break
    gfxFlushBuffers(); gfxSwapBuffers(); gspWaitForVBlank()

  gfxExit()

main()
```

- Hardcoding `ServerIp` is fine for the gate; a nicer version reads it from a
  `romfs:/server.txt` or on-screen keyboard (`swkbd`) later — out of scope for
  proving the round-trip.
- `consoleInit` redirects `echo`/stdout to the top screen, so REPLY text is visible.

## C. The compile/link gate — `verify/ds3/`

Mirrors configy `verify/ds3/`. Contents:
- `verify/ds3/spike.nim` — the §01 raw-socket link spike (kept as a regression).
- `verify/ds3/SPIKE-RESULTS.md` — the §01 findings (symbols resolved, lib order).
- `verify/ds3/README.md` — how to install the toolchain (`dkp-pacman -S 3ds-dev`),
  run `scripts/build_3ds.sh`, start the server, and what PASS looks like.
- The gate itself = `scripts/build_3ds.sh examples/client_3ds.nim` exits 0 and
  produces `client_3ds.3dsx`. This is CI-able (graceful no-op without toolchain;
  real build on this machine).

## D. ctru FFI for the example shell

The `gfxInitDefault/consoleInit/aptMainLoop/hidScanInput/hidKeysDown/
gfxFlushBuffers/gfxSwapBuffers/gspWaitForVBlank/gfxExit/KEY_START` decls are
copy-paste from configy `verify/ds3/ctru.nim`. Put the gfx/apt/input decls in
`netty/ctru3ds.nim` (alongside the SOC wrappers from §02) **or** in a small
example-local module — keep the gfx parts out of netty's core socket path so a
headless 3DS user isn't forced to init graphics. Recommended: SOC wrappers in the
core path's `ctru3ds.nim`; gfx/input decls guarded so the example pulls them but
`newReactor` doesn't require them.

## Exit condition (the whole port's done bar)

1. `scripts/build_3ds.sh examples/client_3ds.nim` → `client_3ds.3dsx` (gate green).
2. `nim c examples/server_lan.nim && ./server_lan` on this machine, bound to LAN IP.
3. `.3dsx` launched on a 3DS on the same WiFi: top screen shows
   `REPLY: you said:hi`, and the server console logs `GOT: hi from <3ds-ip>`.

That two-way exchange is the validation. See §07 for emulator caveats and why (3)
must be real hardware.
