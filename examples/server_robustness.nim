## Verbatim-echo server for the 3DS robustness run (host side).
##
## Echoes every message back unchanged (no "you said:" prefix) so the client can
## assert byte-exact integrity, and logs structured events that corroborate the
## device's claims (see .agents/plans/3ds-robustness/05-result-reporting.md):
##   EVT new/dead, periodic STAT, and an EXACT TOTAL on connection death.
## Bind 0.0.0.0 so a 3DS on WiFi can reach it.

import netty, os

const Port = 1999

var server = newReactor("0.0.0.0", Port)
echo "ROBUSTNESS-SERVER listening on ", server.address
var totalMsgs, totalBytes, largest: int
while true:
  server.tick()
  for c in server.newConnections:
    echo "EVT new ", c.address
  for c in server.deadConnections:
    # Exact total on a deterministic trigger -> host can equality-check device recv.
    echo "EVT dead ", c.address
    echo "TOTAL msgs=", totalMsgs, " bytes=", totalBytes, " largest=", largest
  for msg in server.messages:
    inc totalMsgs
    totalBytes += msg.data.len
    if msg.data.len > largest: largest = msg.data.len
    server.send(msg.conn, msg.data)            # verbatim echo
    if totalMsgs mod 100 == 0 or msg.data.len > 492:
      echo "STAT msgs=", totalMsgs, " bytes=", totalBytes, " largest=", largest
  sleep(1)
