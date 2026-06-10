import flatty/binny, hashes, nativesockets, net, netty/timeseries, random,
    sequtils, std/monotimes, strformat, times, os

when defined(ds3):
  import netty/ctru3ds
elif defined(vita):
  import netty/vitanet

export Port, timeseries

const
  partMagic = 0xFFDDFF33.uint32
  ackMagic = 0xFF33FF11.uint32
  disconnectMagic = 0xFF77FF99.uint32
  punchMagic = 0x00000000.uint32
  unreliableMagic = 0xFF55FF22.uint32
  unreliableSequencedMagic = 0xFFAAFF44.uint32
  reliableHeaderSize = 4 + 4 + 4 + 2 + 2
  unreliableHeaderSize = 4 + 4
  unreliableSequencedHeaderSize = 4 + 4 + 4
  headerSize = reliableHeaderSize
  ackTime = 0.250     ## Seconds to wait before sending the packet again.
  connTimeout = 10.00 ## Seconds to wait until timing-out the connection.
  defaultMaxUdpPacket = 508 - headerSize
  defaultMaxInFlight = 25_000

type
  Channel* = enum
    Reliable
    Unreliable
    UnreliableSequenced

  Address* = object
    ## A host/port of the client.
    host*: string
    port*: Port

  DebugConfig* = object
    tickTime*: float64    ## Override the time processed by calls to tick.
    dropRate*: float32    ## [0, 1] % simulated drop rate.
    readLatency*: float32 ## Min simulated read latency in seconds.
    sendLatency*: float32 ## Min simulated send latency in seconds.
    maxUdpPacket*: int    ## Max size of each outgoing UDP packet in bytes.

  Reactor* = ref object
    ## Main networking system that can open or receive connections.
    r: Rand
    id*: uint32
    address*: Address
    socket: Socket
    time: float64
    maxInFlight*: int                 ## Max bytes in-flight on the socket.
    debug*: DebugConfig

    connections*: seq[Connection]
    newConnections*: seq[Connection]  ## New connections since last tick.
    deadConnections*: seq[Connection] ## Dead connections since last tick.
    messages*: seq[Message]

  ConnectionStats* = object
    inFlight*: int   ## How many bytes are currently in flight.
    inQueue*: int    ## How many bytes are currently waiting to be sent.
    saturated*: bool ## If this conn cannot send until it receives acks.
    latencyTs*: TimeSeries
    throughputTs*: TimedSamples

  Connection* = ref object
    id*: uint32
    reactorId*: uint32
    address*: Address
    stats*: ConnectionStats
    lastActiveTime*: float64

    sendParts: seq[Part]    ## Parts queued to be sent.
    recvParts: seq[Part]    ## Parts that have been read from the socket.
    sendUnreliablePackets: seq[UnreliablePacket]
    recvMessages: seq[PendingMessage]
    sendSequenceNum: uint32 ## Next message sequence num when sending.
    recvSequenceNum: uint32 ## Next message sequence number to receive.
    sendUnreliableSequenceNum: uint32
    recvUnreliableSequenceNum: uint32
    recvUnreliableSequencedSet: bool

  Part = ref object
    ## Part of a Message.
    sequenceNum: uint32 ## The message sequence number.
    connId: uint32      ## The id of the connection this belongs to.
    numParts: uint16    ## How many parts there are to the Message this part of.
    partNum: uint16     ## The part of the Message this is.
    data: string

    # Sending
    queuedTime: float64
    sentTime: float64
    acked: bool
    ackedTime: float64

  UnreliablePacket = object
    channel: Channel
    connId: uint32
    sequenceNum: uint32
    data: string
    queuedTime: float64

  Message* = object
    conn*: Connection
    sequenceNum*: uint32
    channel*: Channel
    data*: string

  PendingMessage = object
    msg: Message
    receivedTime: float64

func initAddress*(host: string, port: int): Address =
  result.host = host
  result.port = Port(port)

func `$`*(address: Address): string =
  ## Address to string.
  &"{address.host}:{address.port.int}"

func `$`*(conn: Connection): string =
  ## Connection to string.
  &"Connection({conn.address}, id:{conn.id}, reactor: {conn.reactorId})"

func `$`*(part: Part): string =
  ## Part to string.
  &"Part({part.sequenceNum}:{part.partNum}/{part.numParts} ACK:{part.acked})"

func `$`*(msg: Message): string =
  ## Message to string.
  &"Message(from: {msg.conn.address} #{msg.sequenceNum}, size:{msg.data.len})"

func hash*(x: Address): Hash =
  ## Computes a hash for the address.
  hash((x.host, x.port))

func genId(reactor: Reactor): uint32 {.inline.} =
  reactor.r.rand(0u32..uint32.high).uint32

func newConnection(reactor: Reactor, address: Address): Connection =
  result = Connection()
  result.id = reactor.genId()
  result.reactorId = reactor.id
  result.address = address

  result.stats.latencyTs = newTimeSeries()
  result.stats.throughputTs = newTimedSamples()

func getConn(reactor: Reactor, connId: uint32): Connection =
  for conn in reactor.connections:
    if conn.id == connId:
      return conn

func read(reactor: Reactor, conn: Connection): (bool, Message) =
  if conn.recvParts.len == 0:
    return

  let
    sequenceNum = conn.recvSequenceNum
    numParts = conn.recvParts[0].numParts

  if conn.recvParts.len < numParts.int:
    return

  var good = true
  for i in 0.uint16 ..< numParts:
    if conn.recvParts[i].ackedTime + reactor.debug.readLatency > reactor.time:
      return

    if not(conn.recvParts[i].sequenceNum == sequenceNum and
      conn.recvParts[i].numParts == numParts and
      conn.recvParts[i].partNum == i):
      good = false
      break

  if not good:
    return

  result[0] = true
  result[1].conn = conn
  result[1].sequenceNum = sequenceNum
  result[1].channel = Reliable

  for i in 0.uint16 ..< numParts:
    result[1].data.add(conn.recvParts[i].data)

  inc conn.recvSequenceNum
  conn.recvParts.delete(0 .. numParts.int - 1)

func divideAndSend(reactor: Reactor, conn: Connection, data: string) =
  ## Divides a packet into parts and gets it ready to be sent.
  assert data.len != 0
  conn.stats.inQueue += data.len

  var
    parts: seq[Part]
    partNum: uint16
    at: int

  while at < data.len:
    var part = Part()
    part.sequenceNum = conn.sendSequenceNum
    part.connId = conn.id
    part.partNum = partNum
    inc partNum

    let maxAt = min(at + reactor.debug.maxUdpPacket, data.len)
    part.data = data[at ..< maxAt]
    at = maxAt
    parts.add(part)

  assert parts.len < high(uint16).int

  for part in parts.mitems:
    part.numParts = parts.len.uint16
    part.queuedTime = reactor.time

  conn.sendParts.add(parts)
  inc conn.sendSequenceNum

proc rawSend(reactor: Reactor, address: Address, packet: string) =
  ## Low level send to a socket.
  if reactor.debug.dropRate != 0:
    if reactor.r.rand(1.0) <= reactor.debug.dropRate:
      return
  try:
    when defined(ds3):
      rawSend3ds(reactor.socket.getFd().cint, address.host,
                 address.port.uint16, packet)
    elif defined(vita):
      rawSendVita(reactor.socket.getFd().cint, address.host,
                  address.port.uint16, packet)
    else:
      reactor.socket.sendTo(address.host, address.port, packet)
  except:
    return

proc sendNeededParts(reactor: Reactor) =
  for conn in reactor.connections:
    var
      inFlight: int
      saturated: bool
    for part in conn.sendParts:
      if inFlight + part.data.len > reactor.maxInFlight:
        saturated = true
        break

      if part.acked or (part.sentTime + ackTime > reactor.time):
        continue

      if part.queuedTime + reactor.debug.sendLatency > reactor.time:
        continue

      inFlight += part.data.len
      conn.stats.inQueue -= part.data.len

      part.sentTime = reactor.time

      var packet = newStringOfCap(headerSize + part.data.len)
      packet.addUint32(partMagic)
      packet.addUint32(part.sequenceNum)
      packet.addUint32(part.connId)
      packet.addUint16(part.partNum)
      packet.addUint16(part.numParts)
      packet.addStr(part.data)

      reactor.rawSend(conn.address, packet)

    conn.stats.inFlight = inFlight
    conn.stats.saturated = saturated

proc sendNeededUnreliablePackets(reactor: Reactor) =
  for conn in reactor.connections:
    var i = 0
    while i < conn.sendUnreliablePackets.len:
      let packetInfo = conn.sendUnreliablePackets[i]
      if packetInfo.queuedTime + reactor.debug.sendLatency > reactor.time:
        inc i
        continue

      let headerLen =
        if packetInfo.channel == UnreliableSequenced:
          unreliableSequencedHeaderSize
        else:
          unreliableHeaderSize
      var packet = newStringOfCap(headerLen + packetInfo.data.len)
      if packetInfo.channel == UnreliableSequenced:
        packet.addUint32(unreliableSequencedMagic)
        packet.addUint32(packetInfo.connId)
        packet.addUint32(packetInfo.sequenceNum)
      else:
        packet.addUint32(unreliableMagic)
        packet.addUint32(packetInfo.connId)
      packet.addStr(packetInfo.data)

      reactor.rawSend(conn.address, packet)
      conn.sendUnreliablePackets.delete(i)

proc sendSpecial(
  reactor: Reactor, conn: Connection, part: Part, magic: uint32
) =
  assert reactor.id == conn.reactorId
  assert conn.id == part.connId

  var packet = newStringOfCap(headerSize)
  packet.addUint32(magic)
  packet.addUint32(part.sequenceNum)
  packet.addUint32(part.connId)
  packet.addUint16(part.partNum)
  packet.addUint16(part.numParts)

  reactor.rawSend(conn.address, packet)

func deleteAckedParts(reactor: Reactor) =
  for conn in reactor.connections:
    var pos, bytesAcked: int
    for part in conn.sendParts:
      if not part.acked:
        break
      inc pos
      bytesAcked += part.data.len

    if pos > 0:
      var minTime = float64.high
      for i in 0 ..< pos:
        let part = conn.sendParts[i]
        minTime = min(minTime, part.queuedTime)

      conn.stats.latencyTs.add((reactor.time - minTime).float32)
      conn.sendParts.delete(0 .. pos - 1)

    conn.stats.throughputTs.add(reactor.time, bytesAcked.float64)

proc readParts(reactor: Reactor) =
  var
    buf = newStringOfCap(reactor.debug.maxUdpPacket + headerSize)
    host: string
    port: Port

  for _ in 0 ..< 1000:
    var byteLen: int
    when defined(ds3):
      # Nim's net.recvFrom pulls in struct sockaddr_in6, which libctru lacks.
      var rport: uint16
      byteLen = recvFrom3ds(
        reactor.socket.getFd().cint,
        buf, reactor.debug.maxUdpPacket + headerSize, host, rport
      )
      if byteLen < 0:
        when defined(nettyMagicSleep):
          sleep(1)
        break
      port = Port(rport)
    elif defined(vita):
      # sceNet has its own SceNetSockaddrIn; Nim's net.recvFrom is unusable here.
      var rport: uint16
      byteLen = recvFromVita(
        reactor.socket.getFd().cint,
        buf, reactor.debug.maxUdpPacket + headerSize, host, rport
      )
      if byteLen < 0:
        when defined(nettyMagicSleep):
          sleep(1)
        break
      port = Port(rport)
    else:
      try:
        byteLen = reactor.socket.recvFrom(
          buf, reactor.debug.maxUdpPacket + headerSize, host, port
        )
      except:
        when defined(nettyMagicSleep):
          sleep(1)
        break

    if byteLen < 4:
      continue

    let address = initAddress(host, port.int)

    var magic = buf.readUint32(0)
    if magic == disconnectMagic:
      if byteLen < 8:
        continue
      let connId = buf.readUint32(4)
      var conn = reactor.getConn(connId)
      if conn != nil:
        reactor.deadConnections.add(conn)
        reactor.connections.delete(reactor.connections.find(conn))
      continue

    if magic == punchMagic:
      # echo &"Received punch through from {address}"
      continue

    let minHeaderSize =
      if magic == unreliableMagic:
        unreliableHeaderSize
      elif magic == unreliableSequencedMagic:
        unreliableSequencedHeaderSize
      else:
        reliableHeaderSize

    if byteLen < minHeaderSize:
      continue

    if magic != partMagic and magic != ackMagic and
      magic != unreliableMagic and magic != unreliableSequencedMagic:
      # Unrecognized packet
      continue

    var part = Part()
    if magic == partMagic or magic == ackMagic:
      part.sequenceNum = buf.readUint32(4)
      part.connId = buf.readUint32(8)
      part.partNum = buf.readUint16(12)
      part.numParts = buf.readUint16(14)
      part.data = buf.readStr(reliableHeaderSize, byteLen - reliableHeaderSize)
    elif magic == unreliableMagic:
      part.connId = buf.readUint32(4)
      part.data = buf.readStr(unreliableHeaderSize, byteLen - unreliableHeaderSize)
    elif magic == unreliableSequencedMagic:
      part.connId = buf.readUint32(4)
      part.sequenceNum = buf.readUint32(8)
      part.data = buf.readStr(
        unreliableSequencedHeaderSize,
        byteLen - unreliableSequencedHeaderSize
      )

    var conn = reactor.getConn(part.connId)
    if conn == nil:
      if magic == partMagic and part.sequenceNum == 0 and part.partNum == 0:
        conn = newConnection(reactor, address)
        conn.id = part.connId
        reactor.connections.add(conn)
        reactor.newConnections.add(conn)
      else:
        continue

    if reactor.debug.dropRate > 0.0:
      if reactor.r.rand(1.0) <= reactor.debug.dropRate:
        continue

    conn.lastActiveTime = reactor.time

    if magic == partMagic:
      part.acked = true
      part.ackedTime = reactor.time
      reactor.sendSpecial(conn, part, ackMagic)

      if part.sequenceNum < conn.recvSequenceNum:
        continue

      var pos: int
      for p in conn.recvParts:
        if p.sequenceNum > part.sequenceNum:
          break

        if p.sequenceNum == part.sequenceNum:
          if p.partNum > part.partNum:
            break

          if p.partNum == part.partNum:
            # Duplicate
            pos = -1
            assert p.data == part.data
            break

        inc pos

      if pos != -1: # If not a duplicate
        conn.recvParts.insert(part, pos)

    elif magic == ackMagic:
      for p in conn.sendParts:
        if p.sequenceNum == part.sequenceNum and
          p.numParts == part.numParts and
          p.partNum == part.partNum:
          if not p.acked:
            p.acked = true
            p.ackedTime = reactor.time

    elif magic == unreliableMagic:
      conn.recvMessages.add(PendingMessage(
        msg: Message(conn: conn, sequenceNum: 0, channel: Unreliable, data: part.data),
        receivedTime: reactor.time
      ))

    elif magic == unreliableSequencedMagic:
      if conn.recvUnreliableSequencedSet and
        part.sequenceNum <= conn.recvUnreliableSequenceNum:
        continue

      conn.recvUnreliableSequencedSet = true
      conn.recvUnreliableSequenceNum = part.sequenceNum
      conn.recvMessages.add(PendingMessage(
        msg: Message(
          conn: conn,
          sequenceNum: part.sequenceNum,
          channel: UnreliableSequenced,
          data: part.data
        ),
        receivedTime: reactor.time
      ))

    else:
      # Unrecognized packet
      discard

func combineParts(reactor: Reactor) =
  for conn in reactor.connections.mitems:
    while true:
      let (gotMsg, msg) = reactor.read(conn)
      if gotMsg:
        reactor.messages.add(msg)
      else:
        break

    var i = 0
    while i < conn.recvMessages.len:
      if conn.recvMessages[i].receivedTime + reactor.debug.readLatency >
        reactor.time:
        break
      reactor.messages.add(conn.recvMessages[i].msg)
      conn.recvMessages.delete(i)

func timeoutConnections(reactor: Reactor) =
  ## See if any connections have timed out.
  var i = 0
  while i < reactor.connections.len:
    let conn = reactor.connections[i]
    if conn.lastActiveTime + connTimeout <= reactor.time:
      reactor.deadConnections.add(conn)
      reactor.connections.delete(i)
      continue
    inc i

proc tick*(reactor: Reactor) =
  if reactor.debug.tickTime != 0:
    reactor.time = reactor.debug.tickTime
  else:
    reactor.time = epochTime()

  reactor.newConnections.setLen(0)
  reactor.deadConnections.setLen(0)
  reactor.messages.setLen(0)

  reactor.sendNeededParts()
  reactor.sendNeededUnreliablePackets()
  reactor.readParts()
  reactor.combineParts()
  reactor.deleteAckedParts()
  reactor.timeoutConnections()

func connect*(reactor: Reactor, address: Address): Connection =
  ## Starts a new connection to an address.
  result = newConnection(reactor, address)
  result.reactorId = reactor.id
  result.lastActiveTime = reactor.time
  reactor.connections.add(result)
  reactor.newConnections.add(result)

func connect*(reactor: Reactor, host: string, port: int): Connection =
  ## Starts a new connection to host and port.
  reactor.connect(initAddress(host, port))

func send*(reactor: Reactor, conn: Connection, data: string) =
  assert reactor.id == conn.reactorId
  reactor.divideAndSend(conn, data)

func maxUnreliablePayload*(reactor: Reactor): int =
  reactor.debug.maxUdpPacket

func maxUnreliableSequencedPayload*(reactor: Reactor): int =
  reactor.debug.maxUdpPacket

proc queueUnreliable(
  reactor: Reactor,
  conn: Connection,
  channel: Channel,
  data: string
) =
  assert reactor.id == conn.reactorId
  assert data.len != 0

  let maxPayload =
    if channel == UnreliableSequenced:
      reactor.maxUnreliableSequencedPayload()
    else:
      reactor.maxUnreliablePayload()
  if data.len > maxPayload:
    raise newException(Defect, "netty: unreliable payload exceeds maximum")

  var packet = UnreliablePacket(
    channel: channel,
    connId: conn.id,
    data: data,
    queuedTime: reactor.time
  )
  if channel == UnreliableSequenced:
    packet.sequenceNum = conn.sendUnreliableSequenceNum
    inc conn.sendUnreliableSequenceNum

  conn.sendUnreliablePackets.add(packet)

proc sendUnreliable*(reactor: Reactor, conn: Connection, data: string) =
  reactor.queueUnreliable(conn, Unreliable, data)

proc sendUnreliableSequenced*(reactor: Reactor, conn: Connection, data: string) =
  reactor.queueUnreliable(conn, UnreliableSequenced, data)

proc sendMagic(
  reactor: Reactor,
  address: Address,
  magic: uint32,
  connId: uint32,
  extra = ""
) =
  var packet = newStringOfCap(4 + 4 + extra.len)
  packet.addUint32(magic)
  packet.addUint32(connId)
  packet.addStr(extra)

  when defined(ds3):
    rawSend3ds(reactor.socket.getFd().cint, address.host,
               address.port.uint16, packet)
  elif defined(vita):
    rawSendVita(reactor.socket.getFd().cint, address.host,
                address.port.uint16, packet)
  else:
    reactor.socket.sendTo(address.host, address.port, packet)

proc disconnect*(reactor: Reactor, conn: Connection) =
  ## Disconnects the connection.
  assert reactor.id == conn.reactorId
  for i in 0 .. 10:
    reactor.sendMagic(conn.address, disconnectMagic, conn.id)
  reactor.deadConnections.add(conn)
  let index = reactor.connections.find(conn)
  if index != -1:
    reactor.connections.delete(index)

proc punchThrough*(reactor: Reactor, address: Address) =
  ## Tries to punch through to host/port.
  for i in 0 .. 10:
    reactor.sendMagic(address, punchMagic, 0, "punch through")

proc punchThrough*(reactor: Reactor, host: string, port: int) =
  ## Tries to punch through to host/port.
  reactor.punchThrough(initAddress(host, port))

proc newReactor*(address: Address): Reactor =
  ## Creates a new reactor with address.
  result = Reactor()
  result.r = initRand(getMonoTime().ticks)
  result.id = result.genId()
  result.maxInFlight = defaultMaxInFlight

  result.address = address
  when defined(ds3):
    # Bring up the 3DS network stack before any socket call, then create the fd
    # directly: SOCU rejects IPPROTO_UDP and Nim's createNativeSocket would OR in
    # the (undefined) SOCK_CLOEXEC. See src/netty/ctru3ds.nim.
    ensureSoc()
    let fd = ctruUdpSocket()
    if fd.int < 0:
      raise newException(OSError, "netty: socket() failed on 3DS: " & socErr())
    result.socket = newSocket(
      fd.SocketHandle,
      Domain.AF_INET,
      SockType.SOCK_DGRAM,
      Protocol.IPPROTO_UDP,
      buffered = false
    )
  elif defined(vita):
    # Bring up the Vita net stack (sysmodule + sceNetInit + sceNetCtl) before any
    # socket call, then create the fd via sceNetSocket (set non-blocking with
    # SO_NBIO inside). Nim's createNativeSocket can't build a sceNet fd. See
    # src/netty/vitanet.nim.
    ensureNet()
    let fd = vitaUdpSocket()
    if fd.int < 0:
      raise newException(OSError, "netty: sceNetSocket failed: " & netErr())
    result.socket = newSocket(
      fd.SocketHandle,
      Domain.AF_INET,
      SockType.SOCK_DGRAM,
      Protocol.IPPROTO_UDP,
      buffered = false
    )
  else:
    result.socket = newSocket(
      Domain.AF_INET,
      SockType.SOCK_DGRAM,
      Protocol.IPPROTO_UDP,
      buffered = false
    )
  when defined(vita):
    # The fd is a sceNet socket id, not a newlib fd, so setBlocking's fcntl path
    # would touch the wrong fd table; non-blocking was already set via SO_NBIO.
    discard
  else:
    result.socket.getFd().setBlocking(false)
  when defined(ds3):
    # A UDP client (ephemeral port 0) needs no explicit bind: sendto auto-binds,
    # and SOCU rejects bind to INADDR_ANY:0. Only bind when a specific port is
    # requested (a 3DS server), and then to the device's own IP (see bindAny3ds).
    if result.address.port != Port(0):
      if not bindAny3ds(result.socket.getFd().cint, result.address.port.uint16):
        raise newException(OSError, "netty: bind() failed on 3DS: " & socErr())
  elif defined(vita):
    # A UDP client (ephemeral port 0) needs no explicit bind: sceNetSendto
    # auto-binds. Only bind when a specific port is requested (a Vita server);
    # sceNet accepts INADDR_ANY (unlike 3DS SOCU). See vitaBind.
    if result.address.port != Port(0):
      if not vitaBind(result.socket.getFd().cint, result.address.port.uint16):
        raise newException(OSError, "netty: sceNetBind failed: " & netErr())
  else:
    result.socket.bindAddr(result.address.port, result.address.host)

  when defined(ds3):
    # getLocalAddr references struct sockaddr_in6 (libctru has no IPv6); use a
    # getsockname-based port fetch instead.
    result.address.port = Port(localPort3ds(result.socket.getFd().cint))
  elif defined(vita):
    # getLocalAddr references struct sockaddr_in6; sceNet has its own sockaddr.
    result.address.port = Port(localPortVita(result.socket.getFd().cint))
  else:
    let (_, portLocal) = result.socket.getLocalAddr()
    result.address.port = portLocal

  result.debug.maxUdpPacket = defaultMaxUdpPacket

  result.tick()

proc newReactor*(host: string, port: int): Reactor =
  ## Creates a new reactor with host and port.
  newReactor(initAddress(host, port))

proc newReactor*(): Reactor =
  ## Creates a new reactor with system chosen address.
  newReactor("", 0)
