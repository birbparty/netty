## netty client for the Sony PS Vita — the converse exerciser.
##
## Connects to a netty server on this machine's LAN IP, sends "hi", and prints the
## reply ("you said:hi") on screen via psvDebugScreen. Build with:
##
##   scripts/build_vita.sh examples/client_vita.nim
##
## then run examples/server_lan.nim on the host and launch client_vita.vpk on a
## Vita (or in Vita3K) on the same WiFi. The host IP is read from
## ux0:data/netty_server.txt (one line "ip" or "ip:port"); if absent it falls back
## to the compiled default below.
##
## PRIMARY ACCEPTANCE (Vita3K + a physical PS Vita): the screen shows
## `REPLY: you said:hi` while the host server logs `GOT: hi from <vita-ip>`. Press
## START to exit. See .agents/plans/vita-support/ (esp. 06/07) for the procedure.
## sceNet bring-up (sysmodule + sceNetInit + sceNetCtl) is handled inside
## newReactor under -d:vita — no networking boilerplate here.

when not defined(vita):
  {.error: "examples/client_vita.nim is Vita-only; build with -d:vita (scripts/build_vita.sh).".}

import netty, std/strutils

# --- Vendored psvDebugScreen unit (on-screen text), example-local only ---------
# The impl is compiled in exactly ONE TU via the vita_debugscreen.c shim; the
# procs are declared bare {.importc.} (no header:) so Nim does not re-include and
# duplicate it. See examples/vita_debugscreen.c and the §06 pinned recipe.
{.compile: "vita_debugscreen.c".}

proc psvDebugScreenInit(): cint {.importc.}
proc psvDebugScreenPuts(text: cstring): cint {.importc, discardable.}

# --- Input (START to quit) + frame pacing + exit, example-local only -----------
type
  SceCtrlData {.importc: "SceCtrlData", header: "<psp2/ctrl.h>", bycopy.} = object
    timeStamp: uint32
    buttons: uint32
    lx, ly, rx, ry: uint8
    reserved: array[16, uint8]

proc sceCtrlPeekBufferPositive(port: cint, pad: ptr SceCtrlData, count: cint): cint
  {.importc, header: "<psp2/ctrl.h>".}
proc sceDisplayWaitVblankStart() {.importc, header: "<psp2/display.h>".}
proc sceKernelExitProcess(res: cint) {.importc, header: "<psp2/kernel/processmgr.h>".}

const SCE_CTRL_START = 0x00000008'u32

# --- Configure for your network ----------------------------------------------
# Override at runtime by placing "ip" or "ip:port" in ux0:data/netty_server.txt.
const
  DefaultIp = "10.0.0.135"   # <-- fallback if ux0:data/netty_server.txt is absent
  DefaultPort = 1999

proc readServer(): (string, int) =
  try:
    let raw = readFile("ux0:data/netty_server.txt").strip()
    let parts = raw.split(':')
    result = (parts[0], if parts.len > 1: parts[1].strip().parseInt else: DefaultPort)
  except CatchableError:
    result = (DefaultIp, DefaultPort)

proc line(s: string) =
  psvDebugScreenPuts((s & "\n").cstring)

proc main() =
  discard psvDebugScreenInit()

  let (serverIp, serverPort) = readServer()
  line("netty Vita client")
  line("target: " & serverIp & ":" & $serverPort)

  var client = newReactor()          # sceNet bring-up runs here
  let c2s = client.connect(serverIp, serverPort)
  client.send(c2s, "hi")
  line("sent 'hi' - waiting for reply (START to exit)")

  var pad: SceCtrlData
  while true:
    client.tick()
    for msg in client.messages:
      line("REPLY: " & msg.data)      # expect "you said:hi"
    discard sceCtrlPeekBufferPositive(0, addr pad, 1)
    if (pad.buttons and SCE_CTRL_START) != 0:
      break
    sceDisplayWaitVblankStart()

  sceKernelExitProcess(0)

main()
