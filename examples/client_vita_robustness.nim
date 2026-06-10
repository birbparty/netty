## netty robustness exerciser for the Sony PS Vita (§07 validation).
##
## Runs the shared phases (examples/robustness_phases.nim) on real hardware:
## large-message fragmentation, sustained ping-pong, sequenced unreliable echo
## receive, clock/timing sanity, and idle/timeout/reconnect. Reads the server IP
## from ux0:data/netty_server.txt and writes an incremental machine-readable
## report to ux0:data/netty_robustness.txt.
##
##   scripts/build_vita.sh examples/client_vita_robustness.nim
##
## Then run examples/server_robustness.nim on the host. See
## .agents/plans/vita-support/07-testing-validation.md (robustness follow-ups).

when not defined(vita):
  {.error: "examples/client_vita_robustness.nim is Vita-only; build with -d:vita.".}

import netty, robustness_phases, std/strutils

# --- Vendored psvDebugScreen unit (on-screen text), example-local only ---------
# Same pinned recipe as examples/client_vita.nim: the impl is compiled in exactly
# one TU via vita_debugscreen.c; the procs are bare {.importc.} with no header.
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

const
  ReportPath = "ux0:data/netty_robustness.txt"
  ServerPath = "ux0:data/netty_server.txt"
  DefaultIp = "10.0.0.135"
  DefaultPort = 1999

var report: seq[string]

proc flushReport(_: string = "") =
  ## Persist the report-so-far; non-fatal on failure (screen still has it). Vita
  ## file I/O via Nim writeFile is best-effort — the on-screen lines and the host
  ## server_robustness.nim log are the two authoritative signals.
  try: writeFile(ReportPath, report.join("\n") & "\n")
  except CatchableError: discard

proc note(s: string) =
  report.add s
  psvDebugScreenPuts((s & "\n").cstring)   # psvDebugScreen has no stdout redirect
  flushReport()                            # incremental + crash-safe

proc readServer(): (string, int) =
  try:
    let raw = readFile(ServerPath).strip()
    let parts = raw.split(':')
    result = (parts[0], if parts.len > 1: parts[1].strip().parseInt else: DefaultPort)
  except CatchableError:
    result = (DefaultIp, DefaultPort)

proc main() =
  discard psvDebugScreenInit()
  note "netty Vita robustness"

  let (ip, port) = readServer()
  var c = newReactor()          # sceNet bring-up runs here
  discard runRobustness(c, ip, port, note, flushReport)

  note ""
  note "DONE - results on ux0:data/netty_robustness.txt. START to exit."
  var pad: SceCtrlData
  while true:
    discard sceCtrlPeekBufferPositive(0, addr pad, 1)
    if (pad.buttons and SCE_CTRL_START) != 0:
      break
    sceDisplayWaitVblankStart()

  sceKernelExitProcess(0)

main()
