## netty client for the Nintendo 3DS — the converse exerciser.
##
## Connects to a netty server on this machine's LAN IP, sends "hi", and prints
## the reply ("you said:hi") on the top screen. Build with:
##
##   scripts/build_3ds.sh examples/client_3ds.nim
##
## then run examples/server_lan.nim on the host and launch client_3ds.3dsx on a
## 3DS on the same WiFi. The host IP is read from sdmc:/netty_server.txt (one line
## "ip" or "ip:port"); if absent it falls back to the compiled default below.
##
## See .agents/plans/3ds-support/ (esp. 06/07) for the full procedure. socInit /
## acInit are handled inside newReactor under -d:ds3 — no boilerplate here.

import netty, std/strutils

# --- Minimal libctru gfx/console/input FFI for the example shell only ---------
{.passC: "-I/opt/devkitpro/libctru/include".}

type
  GfxScreen {.importc: "gfxScreen_t", header: "<3ds.h>".} = enum
    GFX_TOP = 0, GFX_BOTTOM = 1

proc gfxInitDefault() {.importc, header: "<3ds.h>".}
proc gfxExit() {.importc, header: "<3ds.h>".}
proc gfxFlushBuffers() {.importc, header: "<3ds.h>".}
proc gfxSwapBuffers() {.importc, header: "<3ds.h>".}
proc gspWaitForVBlank() {.importc, header: "<3ds.h>".}
proc consoleInit(screen: GfxScreen, con: pointer): pointer
  {.importc, header: "<3ds.h>", discardable.}
proc hidScanInput() {.importc, header: "<3ds.h>".}
proc hidKeysDown(): uint32 {.importc, header: "<3ds.h>".}
proc aptMainLoop(): bool {.importc, header: "<3ds.h>".}

const KEY_START = 1'u32 shl 3

# --- Configure for your network ----------------------------------------------
# Override at runtime by placing "ip" or "ip:port" in sdmc:/netty_server.txt.
const
  DefaultIp = "10.0.0.135"   # <-- fallback if sdmc:/netty_server.txt is absent
  DefaultPort = 1999

proc readServer(): (string, int) =
  try:
    let raw = readFile("sdmc:/netty_server.txt").strip()
    let parts = raw.split(':')
    result = (parts[0], if parts.len > 1: parts[1].strip().parseInt else: DefaultPort)
  except CatchableError:
    result = (DefaultIp, DefaultPort)

proc main() =
  gfxInitDefault()
  consoleInit(GFX_TOP, nil)

  let (serverIp, serverPort) = readServer()
  echo "netty 3DS client"
  echo "target: ", serverIp, ":", serverPort

  var client = newReactor()          # ensureSoc() (acInit+socInit) runs here
  let c2s = client.connect(serverIp, serverPort)
  client.send(c2s, "hi")
  echo "sent 'hi' — waiting for reply (START to exit)"

  while aptMainLoop():
    hidScanInput()
    client.tick()
    for msg in client.messages:
      echo "REPLY: ", msg.data       # expect "you said:hi"
    if (hidKeysDown() and KEY_START) != 0:
      break
    gfxFlushBuffers()
    gfxSwapBuffers()
    gspWaitForVBlank()

  gfxExit()

main()
