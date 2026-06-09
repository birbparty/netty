## §01 Path A probe — does netty's DESKTOP socket path compile+link on VitaSDK?
##
## netty has no `when defined(vita)` socket branch yet, so building it under
## `-d:vita` takes the `else` (desktop std/net) path. If THIS links against the
## VitaSDK newlib BSD-socket compat layer, Path A (reuse Nim's net) is viable.
## If it fails to link (undefined socket/bind/sendto/recvfrom/getaddrinfo), the
## port goes to Path B (direct sceNet FFI). The LINK result is the discriminator,
## not the compile result. See .agents/plans/vita-support/01.
##
##   nim c -d:vita -d:release verify/vita/spike_bsd.nim
##
## A green build = Path A links. Runtime (does it move bytes) is hardware-gated.

import netty

proc main() =
  var client = newReactor()
  let c2s = client.connect("10.0.0.1", 1999)   # numeric host: no DNS
  client.send(c2s, "ping")
  client.tick()

main()
