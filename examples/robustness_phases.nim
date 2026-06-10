## Shared netty robustness phases (§07 validation).
##
## Pure netty — no graphics, no file I/O — so the SAME logic runs in:
##   * examples/client_robustness_desktop.nim  (host, for verifying the harness)
##   * examples/client_3ds_robustness.nim      (3DS, the real on-device run)
## Both drive these phases against examples/server_robustness.nim (verbatim echo).
##
## See .agents/plans/3ds-robustness/ for the design and the reviewer-caught
## subtleties baked in here (sequenceNum is cumulative, not per-phase; the idle
## timeout is measured from conn.lastActiveTime; never index reactor.connections[0]).

import netty, std/[times, monotimes, strutils]

when defined(ds3):
  proc svcSleepThread(ns: int64) {.importc, header: "<3ds.h>".}
  proc napMs(ms: int) = svcSleepThread(ms.int64 * 1_000_000)
elif defined(vita):
  proc sceKernelDelayThread(us: uint32) {.importc, header: "<psp2/kernel/threadmgr.h>".}
  proc napMs(ms: int) = sceKernelDelayThread((ms * 1000).uint32)
else:
  import std/os
  proc napMs(ms: int) = sleep(ms)

type NoteProc* = proc(s: string)

# --- small helpers ---------------------------------------------------------

proc makePayload(n: int): string =
  ## Deterministic, position-dependent pattern so corruption is detectable.
  result = newString(n)
  for i in 0 ..< n:
    result[i] = char((i * 31 + 7) and 0xFF)

proc firstDiffIndex(a, b: string): int =
  let n = min(a.len, b.len)
  for i in 0 ..< n:
    if a[i] != b[i]: return i
  if a.len != b.len: return n
  -1

proc fmt1(x: float): string = formatFloat(x, ffDecimal, 1)
proc fmtMs(s: float): string = formatFloat(s * 1000.0, ffDecimal, 1)

proc isStrictlyIncreasing(s: seq[float]): bool =
  for i in 1 ..< s.len:
    if s[i] <= s[i-1]: return false
  true

proc pump(c: Reactor, timeoutS = 5.0): seq[string] =
  ## Tick until at least one message arrives or timeout; return their payloads.
  ## Uses epochTime() (public) — Reactor.time is private.
  let deadline = epochTime() + timeoutS
  while epochTime() < deadline:
    c.tick()
    if c.messages.len > 0:
      for m in c.messages: result.add m.data
      return
    napMs(2)

# --- phases ----------------------------------------------------------------

proc phaseLarge(c: Reactor, conn: Connection, note: NoteProc): bool =
  ## Phase A: multi-part fragmentation + reassembly round trip.
  result = true
  for n in [500, 1500, 4096]:
    let sent = makePayload(n)
    c.send(conn, sent)
    let got = pump(c, 8.0)
    let parts = (n + 491) div 492
    if got.len >= 1 and got[0] == sent:
      note "large." & $n & "=PASS parts~" & $parts
    elif got.len == 0:
      note "large." & $n & "=FAIL timeout"
      result = false
    else:
      note "large." & $n & "=FAIL len=" & $got[0].len &
        " firstDiff=" & $firstDiffIndex(sent, got[0])
      result = false

proc phaseLockstep(c: Reactor, conn: Connection, note: NoteProc,
                   rounds = 300): bool =
  ## Phase B1: send/await/verify per round. Compares echo CONTENT (not seq).
  var ok, lost = 0
  var minRtt = 1e9
  var maxRtt = 0.0
  var sumRtt = 0.0
  for n in 0 ..< rounds:
    let payload = "ping " & $n
    let t0 = epochTime()
    c.send(conn, payload)
    let got = pump(c, 3.0)
    let rtt = epochTime() - t0
    if got.len >= 1 and got[0] == payload:
      inc ok
      minRtt = min(minRtt, rtt); maxRtt = max(maxRtt, rtt); sumRtt += rtt
    else:
      inc lost
  let endedBy = if lost == 0: "complete" else: "withloss"
  note "pp.lockstep ok=$1/$2 lost=$3 rttMs[min/avg/max]=$4/$5/$6 endedBy=$7" %
    [$ok, $rounds, $lost,
     fmtMs(if ok > 0: minRtt else: 0.0), fmtMs(sumRtt / max(ok, 1).float),
     fmtMs(maxRtt), endedBy]
  ok == rounds and lost == 0

proc phasePipelined(c: Reactor, conn: Connection, note: NoteProc,
                    count = 500): bool =
  ## Phase B2: fire all, drain, verify order/dup/loss. NOTE: msg.sequenceNum is
  ## the connection's CUMULATIVE recvSequenceNum (~303 by now), not 0 — anchor to
  ## the first observed seq + a local index; key integrity to the local index.
  for n in 0 ..< count:
    c.send(conn, "seq " & $n)
  var recvd = 0
  var base = -1
  var dupes, gaps, mism = 0
  let deadline = epochTime() + 20.0
  while recvd < count and epochTime() < deadline:
    c.tick()
    for m in c.messages:
      if base < 0: base = m.sequenceNum.int
      let expectSeq = base + recvd
      if m.sequenceNum.int == expectSeq:
        if m.data != "seq " & $recvd: inc mism
        inc recvd
      elif m.sequenceNum.int < expectSeq:
        inc dupes
      else:
        inc gaps
    napMs(1)
  let endedBy = if recvd == count: "complete" else: "deadline"
  note "pp.pipe recv=$1/$2 dupes=$3 gaps=$4 mism=$5 endedBy=$6" %
    [$recvd, $count, $dupes, $gaps, $mism, endedBy]
  recvd == count and dupes == 0 and gaps == 0 and mism == 0

proc phaseUnreliableSequenced(c: Reactor, conn: Connection, note: NoteProc,
                              count = 500): bool =
  ## Phase E: sequenced unreliable latest-wins traffic while reliable pings
  ## still round-trip. Drains c.messages directly because channel matters.
  const reliableEvery = 50
  var reliableSent = 0
  for n in 0 ..< count:
    c.sendUnreliableSequenced(conn, "useq " & $n)
    if n mod reliableEvery == 0:
      c.send(conn, "urel ping " & $reliableSent)
      inc reliableSent

  var
    unreliableRecv = 0
    reliableRecv = 0
    staleOrDup = 0
    badChannel = 0
    reliableMismatch = 0
    lastPayloadSeq = -1

  let deadline = epochTime() + 10.0
  while reliableRecv < reliableSent and epochTime() < deadline:
    c.tick()
    for m in c.messages:
      case m.channel
      of UnreliableSequenced:
        if m.data.startsWith("useq "):
          let payloadSeq = parseInt(m.data[5 .. ^1])
          if payloadSeq <= lastPayloadSeq:
            inc staleOrDup
          else:
            lastPayloadSeq = payloadSeq
            inc unreliableRecv
        else:
          inc badChannel
      of Reliable:
        let expected = "urel ping " & $reliableRecv
        if m.data == expected:
          inc reliableRecv
        elif m.data.startsWith("urel ping "):
          inc reliableMismatch
        else:
          inc badChannel
      of Unreliable:
        inc badChannel
    if c.deadConnections.len > 0:
      break
    napMs(1)

  let lossPct =
    if count > 0: 100.0 * (count - unreliableRecv).float / count.float
    else: 0.0
  note "unrel.seq recv=$1/$2 lossPct=$3 staleDup=$4 reliable=$5/$6 mism=$7 bad=$8" %
    [$unreliableRecv, $count, fmt1(lossPct), $staleOrDup,
     $reliableRecv, $reliableSent, $reliableMismatch, $badChannel]

  unreliableRecv > 0 and reliableRecv == reliableSent and staleOrDup == 0 and
    reliableMismatch == 0 and badChannel == 0 and c.deadConnections.len == 0

proc phaseTiming(c: Reactor, note: NoteProc): bool =
  ## Phase C: the clock advances at wall-clock rate (drives ACK/resend/timeout).
  var samples: seq[float]
  let t0 = epochTime()
  let m0 = getMonoTime()
  for i in 0 ..< 5:
    napMs(200)
    samples.add epochTime()
  let wall = epochTime() - t0
  let mono = (getMonoTime() - m0).inMilliseconds.float / 1000.0
  let monotonic = isStrictlyIncreasing(samples)
  note "timing wall=$1s mono=$2s monotonic=$3 (expect ~1.0s)" %
    [fmt1(wall), fmt1(mono), $monotonic]
  monotonic and wall >= 0.5 and wall <= 1.6

proc phaseIdle(c: Reactor, conn: Connection, ip: string, port: int,
               note: NoteProc, flush: NoteProc = nil): bool =
  ## Phase D: heartbeat survival (D1), silent ~10s timeout (D2), reconnect (D3).
  ## Hold the `conn` ref — never index c.connections[0] (timeouts mutate it).
  result = true

  # D1 — survive under heartbeat well past connTimeout(10s).
  var died = false
  let hbEnd = epochTime() + 18.0
  var nextHb = 0.0
  while epochTime() < hbEnd:
    if epochTime() >= nextHb:
      c.send(conn, "hb"); nextHb = epochTime() + 3.0
    c.tick()
    if c.deadConnections.len > 0: died = true
    napMs(20)
  note "idle.heartbeat survived18s=" & $(not died)
  if not flush.isNil: flush("")
  if died: result = false

  # D2 — go silent; measure timeout from the connection's last activity, NOT now.
  let base = conn.lastActiveTime
  var timedOutAt = -1.0
  let hardStop = epochTime() + 15.0
  while epochTime() < hardStop:
    c.tick()
    if c.deadConnections.len > 0:
      timedOutAt = epochTime() - base
      break
    napMs(20)
  note "idle.silentTimeoutS=" & fmt1(timedOutAt) & " (expect ~10)"
  if not (timedOutAt >= 9.0 and timedOutAt <= 12.0): result = false

  # D3 — reconnect on a fresh connection and round-trip.
  let conn2 = c.connect(ip, port)
  c.send(conn2, "again")
  let got = pump(c, 5.0)
  let ok = got.len >= 1 and got[0] == "again"
  note "idle.reconnect=" & (if ok: "PASS" else: "FAIL")
  if not ok: result = false

# --- driver ----------------------------------------------------------------

proc runRobustness*(c: Reactor, ip: string, port: int,
                    note: NoteProc, flush: NoteProc = nil): bool =
  ## Run all phases on ONE shared connection (the cumulative-sequence scenario),
  ## reconnecting only in D3. Returns overall PASS. `note` records a line
  ## (screen + file); optional `flush` persists the report between phases.
  note "target=" & ip & ":" & $port
  let conn = c.connect(ip, port)
  var allOk = true
  allOk = phaseLarge(c, conn, note) and allOk
  if not flush.isNil: flush("")
  allOk = phaseLockstep(c, conn, note) and allOk
  if not flush.isNil: flush("")
  allOk = phasePipelined(c, conn, note) and allOk
  if not flush.isNil: flush("")
  allOk = phaseUnreliableSequenced(c, conn, note) and allOk
  if not flush.isNil: flush("")
  allOk = phaseTiming(c, note) and allOk
  if not flush.isNil: flush("")
  allOk = phaseIdle(c, conn, ip, port, note, flush) and allOk
  note "OVERALL=" & (if allOk: "PASS" else: "FAIL")
  allOk
