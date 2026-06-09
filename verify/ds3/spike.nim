## §01 socket-layer link spike — the gating step of the 3DS port.
##
## Exercises netty's full socket lifecycle on the 3DS path with no graphics, so
## a clean cross-compile + link proves the socket FFI and netty itself build
## against devkitARM + libctru. It does NOT prove sockets move bytes (that needs
## hardware — see .agents/plans/3ds-support/07). Build via:
##
##   scripts/build_3ds.sh verify/ds3/spike.nim
##
## A green build = Bar 1 (compile + link gate) passes.

import netty

proc main() =
  # newReactor drives the whole 3DS path: ensureSoc (acInit+socInit), direct
  # ctruUdpSocket(), setBlocking, and the raw bindAny3ds bypass.
  var client = newReactor()
  let c2s = client.connect("10.0.0.1", 1999)   # numeric host: no getAddrInfo
  client.send(c2s, "ping")
  # One tick runs sendNeededParts -> rawSend3ds and readParts -> recvFrom.
  client.tick()

main()
