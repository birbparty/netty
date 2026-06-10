## netty robustness exerciser for the Nintendo 3DS (§07 validation).
##
## Runs the shared phases (examples/robustness_phases.nim) on real hardware:
## large-message fragmentation, sustained ping-pong, sequenced unreliable echo
## receive, clock/timing sanity, and idle/timeout/reconnect. Reads the server IP
## from sdmc:/netty_server.txt and writes an incremental machine-readable report
## to sdmc:/netty_robustness.txt.
##
##   scripts/build_3ds.sh examples/client_3ds_robustness.nim
##
## Then run examples/server_robustness.nim on the host. See
## .agents/plans/3ds-robustness/07-build-run-procedure.md.

import netty, robustness_phases, std/strutils

# --- Minimal libctru gfx/console/input FFI for the shell ---------------------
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

const
  ReportPath = "sdmc:/netty_robustness.txt"
  ServerPath = "sdmc:/netty_server.txt"
  DefaultIp = "10.0.0.135"
  DefaultPort = 1999

var report: seq[string]

proc flushReport(_: string = "") =
  ## Persist the report-so-far; non-fatal on failure (screen still has it).
  try: writeFile(ReportPath, report.join("\n") & "\n")
  except CatchableError: discard

proc note(s: string) =
  report.add s
  echo s            # consoleInit redirects stdout to the top screen
  flushReport()     # incremental + crash-safe (~11 lines total, cheap)

proc readServer(): (string, int) =
  try:
    let raw = readFile(ServerPath).strip()
    let parts = raw.split(':')
    result = (parts[0], if parts.len > 1: parts[1].strip().parseInt else: DefaultPort)
  except CatchableError:
    result = (DefaultIp, DefaultPort)

proc main() =
  gfxInitDefault()
  consoleInit(GFX_TOP, nil)
  echo "netty 3DS robustness"

  let (ip, port) = readServer()
  var c = newReactor()
  discard runRobustness(c, ip, port, note, flushReport)

  echo "\nDONE — results on sdmc:/netty_robustness.txt. START to exit."
  while aptMainLoop():
    hidScanInput()
    if (hidKeysDown() and KEY_START) != 0: break
    gfxFlushBuffers()
    gfxSwapBuffers()
    gspWaitForVBlank()

  gfxExit()

main()
