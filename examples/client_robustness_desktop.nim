## Desktop verifier for the robustness harness.
##
## Runs the exact same phases as the 3DS/Vita clients
## (examples/robustness_phases.nim) against examples/server_robustness.nim,
## including sequenced unreliable echo receive, printing each result line to stdout.
## Use this to validate the harness LOGIC on the host before building for 3DS:
##
##   nim c -r examples/server_robustness.nim        # in one terminal
##   nim c -r examples/client_robustness_desktop.nim [ip]   # in another
##
## Default target is 127.0.0.1:1999. Exit code is 0 on overall PASS, 1 on FAIL.

import netty, robustness_phases, os

let ip = if paramCount() >= 1: paramStr(1) else: "127.0.0.1"
const Port = 1999

var c = newReactor()
proc note(s: string) = echo s

let ok = runRobustness(c, ip, Port, note)
quit(if ok: 0 else: 1)
