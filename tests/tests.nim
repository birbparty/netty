import flatty/binny, os, strformat

include netty

var nextPortNumber = 3000
proc nextPort(): int =
  ## Use next port, so that we don't reuse ports during test.
  result = nextPortNumber
  inc nextPortNumber

proc establish(client, server: Reactor): Connection =
  result = client.connect(server.address)
  client.send(result, "hello")
  client.tick()
  server.tick()
  doAssert server.messages.len == 1
  doAssert server.messages[0].channel == Reliable
  doAssert server.messages[0].data == "hello"
  client.tick()
  doAssert result.sendParts.len == 0

proc sequencedPacket(connId, sequenceNum: uint32, data: string): string =
  result = newStringOfCap(unreliableSequencedHeaderSize + data.len)
  result.addUint32(unreliableSequencedMagic)
  result.addUint32(connId)
  result.addUint32(sequenceNum)
  result.addStr(data)

proc unreliablePacket(connId: uint32, data: string): string =
  result = newStringOfCap(unreliableHeaderSize + data.len)
  result.addUint32(unreliableMagic)
  result.addUint32(connId)
  result.addStr(data)

block:
  # Text simple send.
  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor()
  var c2s = client.connect(server.address)
  client.send(c2s, "hi")
  client.tick()
  server.tick()
  doAssert server.messages.len == 1
  doAssert server.messages[0].data == "hi"
  doAssert server.messages[0].channel == Reliable

block:
  # Unreliable send/receive.
  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor("127.0.0.1", nextPort())
  var c2s = establish(client, server)

  client.sendUnreliable(c2s, "snap")
  client.tick()
  server.tick()

  doAssert server.messages.len == 1
  doAssert server.messages[0].data == "snap"
  doAssert server.messages[0].channel == Unreliable
  doAssert server.messages[0].sequenceNum == 0
  doAssert server.messages[0].conn == server.connections[0]

block:
  # Unreliable sequenced send/receive.
  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor("127.0.0.1", nextPort())
  var c2s = establish(client, server)

  for i in 0.uint32 ..< 3.uint32:
    client.sendUnreliableSequenced(c2s, "seq " & $i)
    client.tick()
    server.tick()
    doAssert server.messages.len == 1
    doAssert server.messages[0].channel == UnreliableSequenced
    doAssert server.messages[0].sequenceNum == i
    doAssert server.messages[0].data == "seq " & $i

block:
  # Unreliable sequenced stale and duplicate drop.
  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor("127.0.0.1", nextPort())
  var c2s = establish(client, server)

  client.rawSend(c2s.address, sequencedPacket(c2s.id, 10, "seq 10"))
  client.tick()
  server.tick()
  doAssert server.messages.len == 1
  doAssert server.messages[0].channel == UnreliableSequenced
  doAssert server.messages[0].sequenceNum == 10
  doAssert server.messages[0].data == "seq 10"

  client.rawSend(c2s.address, sequencedPacket(c2s.id, 9, "seq 9"))
  client.tick()
  server.tick()
  doAssert server.messages.len == 0

  client.rawSend(c2s.address, sequencedPacket(c2s.id, 10, "seq 10 again"))
  client.tick()
  server.tick()
  doAssert server.messages.len == 0

block:
  # Unreliable payload size limits.
  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor("127.0.0.1", nextPort())
  var c2s = establish(client, server)

  doAssert client.maxUnreliablePayload() == client.debug.maxUdpPacket
  doAssert client.maxUnreliableSequencedPayload() == client.debug.maxUdpPacket

  doAssertRaises(Defect):
    client.sendUnreliable(c2s, newString(client.maxUnreliablePayload() + 1))
  doAssertRaises(Defect):
    client.sendUnreliableSequenced(
      c2s, newString(client.maxUnreliableSequencedPayload() + 1)
    )

  let atLimit = newString(client.maxUnreliablePayload())
  client.sendUnreliable(c2s, atLimit)
  client.tick()
  server.tick()
  doAssert server.messages.len == 1
  doAssert server.messages[0].data == atLimit

  server.debug.maxUdpPacket = 64
  client.debug.maxUdpPacket = 64
  let smallLimit = newString(client.maxUnreliableSequencedPayload())
  client.sendUnreliableSequenced(c2s, smallLimit)
  client.tick()
  server.tick()
  doAssert server.messages.len == 1
  doAssert server.messages[0].data == smallLimit

block:
  # Unreliable unknown connection drop.
  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor("127.0.0.1", nextPort())
  let connId = 0x12345678.uint32

  client.rawSend(server.address, unreliablePacket(connId, "ghost"))
  client.rawSend(server.address, sequencedPacket(connId, 1, "ghost seq"))
  client.tick()
  server.tick()

  doAssert server.newConnections.len == 0
  doAssert server.connections.len == 0
  doAssert server.messages.len == 0

block:
  # Unreliable drop rate is fire-and-forget.
  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor("127.0.0.1", nextPort())
  var c2s = establish(client, server)

  client.debug.dropRate = 1.0
  client.sendUnreliable(c2s, "drop")
  client.sendUnreliableSequenced(c2s, "drop seq")
  client.tick()
  server.tick()
  doAssert server.messages.len == 0

  client.debug.dropRate = 0.0
  client.tick()
  server.tick()
  doAssert server.messages.len == 0

  client.sendUnreliable(c2s, "fresh")
  client.sendUnreliableSequenced(c2s, "fresh seq")
  client.tick()
  server.tick()
  doAssert server.messages.len == 2

block:
  # Unreliable receive-side drop rate.
  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor("127.0.0.1", nextPort())
  var c2s = establish(client, server)

  server.debug.dropRate = 1.0
  client.sendUnreliable(c2s, "drop")
  client.tick()
  server.tick()
  doAssert server.messages.len == 0

  server.debug.dropRate = 0.0
  client.sendUnreliable(c2s, "fresh")
  client.tick()
  server.tick()
  doAssert server.messages.len == 1
  doAssert server.messages[0].data == "fresh"

block:
  # Unreliable packets refresh activity for known connections.
  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor("127.0.0.1", nextPort())
  var c2s = establish(client, server)

  for t in [2.0, 5.0, 8.0, 11.0]:
    client.debug.tickTime = t
    server.debug.tickTime = t
    client.sendUnreliable(c2s, "hb")
    client.tick()
    server.tick()
    doAssert server.deadConnections.len == 0
    doAssert server.connections.len == 1

  server.debug.tickTime = 11.0 + connTimeout
  server.tick()
  doAssert server.deadConnections.len == 1

block:
  # Read/send latency applies to reliable and unreliable messages.
  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor("127.0.0.1", nextPort())
  client.debug.tickTime = 1.0
  server.debug.tickTime = 1.0
  client.tick()
  server.tick()
  var c2s = client.connect(server.address)

  server.debug.readLatency = 0.5
  client.send(c2s, "reliable")
  client.tick()
  server.tick()
  doAssert server.messages.len == 0
  server.debug.tickTime = 1.6
  server.tick()
  doAssert server.messages.len == 1
  doAssert server.messages[0].data == "reliable"

  client.debug.tickTime = 2.0
  server.debug.tickTime = 2.0
  client.debug.sendLatency = 0.5
  client.sendUnreliable(c2s, "delayed send")
  client.tick()
  server.tick()
  doAssert server.messages.len == 0
  client.debug.tickTime = 2.6
  client.tick()
  server.tick()
  doAssert server.messages.len == 0
  server.debug.tickTime = 2.6
  server.tick()
  doAssert server.messages.len == 1
  doAssert server.messages[0].data == "delayed send"

block:
  # Unreliable traffic does not consume reliable flow control.
  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor("127.0.0.1", nextPort())
  client.debug.maxUdpPacket = 100
  client.maxInFlight = 100
  var c2s = establish(client, server)

  var buffer = newString(500)
  client.send(c2s, buffer)
  for i in 0 ..< 20:
    client.sendUnreliable(c2s, "u" & $i)
  client.tick()

  doAssert c2s.stats.saturated == true
  doAssert c2s.stats.inFlight == 100
  doAssert c2s.sendParts.len == 5

block:
  # Mixed reliable/unreliable traffic.
  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor("127.0.0.1", nextPort())
  var c2s = establish(client, server)
  var buffer = newString(2000)

  client.send(c2s, buffer)
  for i in 0 ..< 10:
    client.sendUnreliable(c2s, "u" & $i)
    client.sendUnreliableSequenced(c2s, "s" & $i)

  var gotReliable = false
  for i in 0 ..< 20:
    client.tick()
    server.tick()
    for msg in server.messages:
      if msg.channel == Reliable and msg.data == buffer:
        gotReliable = true
    if gotReliable:
      break
  doAssert gotReliable

block:
  # Tewxt sends and acks.

  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor("127.0.0.1", nextPort())

  # connect
  var c2s = client.connect(server.address)

  # client --------- 'hey you' ----------> server

  client.send(c2s, "hey you")
  client.tick()
  server.tick()

  # server should have message
  doAssert server.messages.len == 1

  # client should have part ACK:false
  doAssert client.connections[0].sendParts.len == 1
  doAssert client.connections[0].recvParts.len == 0

  server.tick() # get message, ack message
  client.tick() # get ack

  # client should not have any parts now, acked parts deleted
  doAssert client.connections[0].sendParts.len == 0
  doAssert client.connections[0].recvParts.len == 0

  # id should match
  doAssert server.connections[0].id == client.connections[0].id

block:
  # Text single client disconnect.
  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor()
  client.debug.tickTime = 1.0
  client.tick()
  var c2s = client.connect(server.address)
  client.send(c2s, "hi")
  client.tick()
  server.tick()
  client.tick()
  doAssert len(server.messages) == 1, $server.messages.len
  doAssert len(server.connections) == 1, $server.connections.len
  client.debug.tickTime = 1.0 + connTimeout
  client.tick()
  doAssert len(client.deadConnections) == 1
  doAssert len(client.connections) == 0

block:
  # Text large message.

  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor("127.0.0.1", nextPort())

  doAssert client.debug.maxUdpPacket == 492
  var buffer = "large:"
  for i in 0 ..< 1000:
    buffer.add "<data>"
  doAssert buffer.len == 6006
  var c2s = client.connect(server.address)
  client.send(c2s, buffer)

  for i in 0 ..< 10:
    client.tick()
    server.tick()

    for msg in server.messages:
      # large packets match
      doAssert msg.data == buffer

block:
  # Stress test many messages.

  var dataToSend = newSeq[string]()

  for i in 0 ..< 1000:
    dataToSend.add &"data #{i}, its cool!"

  # stress
  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor("127.0.0.1", nextPort())
  var c2s = client.connect(server.address)
  for d in dataToSend:
    client.send(c2s, d)
  for i in 0 ..< 1000:
    client.tick()
    server.tick()
    sleep(1)
    for msg in server.messages:
      var index = dataToSend.find(msg.data)
      # make sure message is there
      doAssert index != -1
      dataToSend.delete(index)
    if dataToSend.len == 0: break
  # make sure all messages made it
  doAssert dataToSend.len == 0, &"datatoSend.len: {datatoSend.len}"

block:
  # Stress test many messages with packet loss 10%.

  var dataToSend = newSeq[string]()
  for i in 0 ..< 1000:
    dataToSend.add &"data #{i}, its cool!"

  # stress
  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor("127.0.0.1", nextPort())
  client.debug.dropRate = 0.2 # 20% packet loss rate is broken for most things

  var c2s = client.connect(server.address)
  for d in dataToSend:
    client.send(c2s, d)
  for i in 0 ..< 1000:
    client.tick()
    server.tick()
    sleep(2)
    for msg in server.messages:
      var index = dataToSend.find(msg.data)
      # make sure message is there
      doAssert index != -1
      dataToSend.delete(index)
    if dataToSend.len == 0: break
  # make sure all messages made it
  doAssert dataToSend.len == 0

block:
  # Stress test many clients.

  var dataToSend = newSeq[string]()
  for i in 0 ..< 100:
    dataToSend.add &"data #{i}, its cool!"

  # stress
  var server = newReactor("127.0.0.1", nextPort())
  for d in dataToSend:
    var client = newReactor()
    var c2s = client.connect(server.address)
    client.send(c2s, d)
    client.tick()

  server.debug.tickTime = 1.0
  server.tick()

  doAssert len(server.connections) == 100
  doAssert len(server.newConnections) == 100

  for msg in server.messages:
    var index = dataToSend.find(msg.data)
    # make sure message is there
    doAssert index != -1
    dataToSend.delete(index)
  # make sure all messages made it
  doAssert dataToSend.len == 0

  server.debug.tickTime = 1.0 + connTimeout
  server.tick()

  doAssert len(server.connections) == 0, $server.connections.len
  doAssert len(server.deadConnections) == 100, $server.deadConnections.len

block:
  # Test punch through.
  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor()
  var c2s = client.connect(server.address)
  client.punchThrough(server.address)
  client.send(c2s, "hi")
  client.tick()
  server.tick()
  doAssert server.messages.len == 1
  doAssert server.messages[0].data == "hi"

block:
  # Test maxUdpPacket and maxInFlight.

  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor("127.0.0.1", nextPort())

  client.debug.maxUdpPacket = 100
  client.maxInFlight = 10_000

  var buffer = "large:"
  for i in 0 ..< 1000:
    buffer.add "<data>"

  var c2s = client.connect(server.address)
  client.send(c2s, buffer)
  client.send(c2s, buffer)

  doAssert c2s.sendParts.len == 122

  client.tick() # can only send 100 parts due to maxInFlight and maxUdpPacket

  doAssert c2s.stats.saturated == true

  server.tick() # receives 100 parts, sends acks back

  doAssert server.messages.len == 1, &"len: {server.messages.len}"
  doAssert c2s.stats.inFlight < client.maxInFlight,
    &"stats.inFlight: {c2s.stats.inFlight}"
  doAssert c2s.stats.saturated == true

  client.tick() # process the 100 acks, 22 parts left in flight

  doAssert c2s.sendParts.len == 22
  doAssert c2s.stats.inFlight == 2106, &"stats.inFlight: {c2s.stats.inFlight}"
  doAssert c2s.stats.saturated == false

  server.tick() # process the last 22 parts, send 22 acks

  doAssert server.messages.len == 1, &"len: {server.messages.len}"

  client.tick() # receive the 22 acks

  doAssert c2s.sendParts.len == 0
  doAssert c2s.stats.inFlight == 0, &"stats.inFlight: {c2s.stats.inFlight}"
  doAssert c2s.stats.saturated == false
  doAssert c2s.stats.latencyTs.avg() > 0
  doAssert c2s.stats.throughputTs.avg() > 0

block:
  # Test retry.

  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor("127.0.0.1", nextPort())

  var c2s = client.connect(server.address)
  client.send(c2s, "test")

  client.tick()

  doAssert c2s.sendParts.len == 1

  let firstSentTime = c2s.sendParts[0].sentTime

  client.debug.tickTime = epochTime() + ackTime

  client.tick()

  doAssert c2s.sendParts[0].sentTime != firstSentTime # We sent the part again

block:
  # Test junk data.

  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor("127.0.0.1", nextPort())

  var c2s = client.connect(server.address)

  client.rawSend(c2s.address, "asdf")

  client.tick()
  server.tick()

  # No new connection, no crash
  doAssert server.newConnections.len == 0
  doAssert server.connections.len == 0

  var msg = ""
  msg.addUint32(partMagic)
  msg.addStr("aasdfasdfaasdfaasdfasdfsdfsdasdfasdfsaasdfasdffsadfaasdfasdfa")

  client.rawSend(c2s.address, msg)

  client.tick()
  server.tick()

  # No new connection, no crash
  doAssert server.newConnections.len == 0
  doAssert server.connections.len == 0

block:
  # Text disconnect packet.
  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor()
  var c2s = client.connect(server.address)

  client.send(c2s, "hi")
  client.tick()
  server.tick()

  doAssert len(server.messages) == 1
  doAssert len(server.connections) == 1
  doAssert len(client.connections) == 1

  client.disconnect(c2s)

  doAssert len(client.deadConnections) == 1
  doAssert len(client.connections) == 0

  client.tick()
  server.tick()

  doAssert len(server.deadConnections) == 1
  doAssert len(server.connections) == 0

block:
  # Test mange larger messages.
  var server = newReactor("127.0.0.1", nextPort())
  var client = newReactor("127.0.0.1", nextPort())

  client.maxInFlight = 1000

  var buffer = ""
  for i in 0 ..< 10_000:
    buffer.add "F"

  var c2s = client.connect(server.address)

  for p in 0 ..< 20:
    client.send(c2s, buffer)

  var gotNumber = 0

  while true:
    client.tick()
    server.tick()
    gotNumber += server.messages.len
    for msg in server.messages:
      doAssert msg.data == buffer
    if client.connections.len == 0:
      break

  doAssert gotNumber == 20

block:
  var server = newReactor("127.0.0.1", nextPort())
  for i in 0 ..< 100:
    server.tick()
    for msg in server.messages:
      echo "GOT MESSAGE: ", msg.data
      server.send(msg.conn, "you said:" & msg.data)
    if i == 10:
      var client = newReactor()
      var c2s = client.connect(server.address)
      client.send(c2s, "hi")
      client.disconnect(c2s)
      client.disconnect(c2s)
