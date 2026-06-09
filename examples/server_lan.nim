## netty echo server bound to all interfaces, for the 3DS converse test.
##
## Unlike examples/server.nim (which binds 127.0.0.1), this binds 0.0.0.0 so a
## 3DS on the same WiFi can reach it. Run it on the host machine, note the LAN
## IP (`ipconfig getifaddr en0` on macOS), and point examples/client_3ds.nim at
## that IP. Allow inbound UDP on the port through the firewall.

import netty, os

const Port = 1999

var server = newReactor("0.0.0.0", Port)
echo "netty server listening on ", server.address
echo "Reach me from the 3DS at <this-machine-LAN-IP>:", Port
while true:
  server.tick()
  for conn in server.newConnections:
    echo "[new] ", conn.address
  for conn in server.deadConnections:
    echo "[dead] ", conn.address
  for msg in server.messages:
    echo "GOT: ", msg.data, " from ", msg.conn.address
    server.send(msg.conn, "you said:" & msg.data)
  sleep(1)
