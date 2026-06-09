# §03 — Phase B: sustained ping-pong

## What it proves

Many messages over a sustained period: no loss, no duplicates, strict in-order
delivery, and no stall — netty's core guarantee, exercised at volume over a real
(jittery, occasionally lossy) WiFi link. Two sub-phases stress different things.

## B1 — lock-step (latency + per-round reliability)

Send `ping <n>`, await its echo, verify, advance. Measures round-trip latency and
proves every single round completes.

```nim
proc phaseSustainedLockstep(c: Reactor, conn: Connection, rounds = 300) =
  var ok, lost = 0
  var minRtt = 1e9
  var maxRtt = 0.0
  var sumRtt = 0.0
  for n in 0 ..< rounds:
    let payload = "ping " & $n
    let t0 = epochTime()
    c.send(conn, payload)
    let got = pump(c, timeoutS = 3.0)
    let rtt = epochTime() - t0
    if got.len == 1 and got[0] == payload:
      inc ok
      minRtt = min(minRtt, rtt); maxRtt = max(maxRtt, rtt); sumRtt += rtt
    else:
      inc lost
      note "pp.lockstep.round=$1 FAIL got=$2" % [$n, $got]
  note "pp.lockstep ok=$1/$2 lost=$3 rttMs[min/avg/max]=$4/$5/$6" %
    [$ok, $rounds, $lost,
     fmtMs(minRtt), fmtMs(sumRtt / max(ok,1).float), fmtMs(maxRtt)]
```

PASS = `ok == rounds`, `lost == 0`. The RTT stats double as a sanity check that
the clock advances (Phase C) and that the link is real (nonzero, plausible ms).

## B2 — pipelined (throughput + flow-control + ordering at volume)

Fire many messages **without** waiting, then drain all echoes and verify the whole
sequence is intact and in order via `msg.sequenceNum`. This pushes the in-flight
window (`maxInFlight = 25_000`) and the ACK machinery, which lock-step never does.

```nim
proc phaseSustainedPipelined(c: Reactor, conn: Connection, count = 500) =
  for n in 0 ..< count:
    c.send(conn, "seq " & $n)               # ~6-8 B each; 500 * ~8 < 25 KB window
  var recvd = 0                             # OUR 0-based count of received echoes
  var base = -1                             # the connection's seq of the 1st echo
  var dupes, gaps, mism = 0
  let deadline = epochTime() + 20.0
  while recvd < count and epochTime() < deadline:
    c.tick()
    for m in c.messages:
      if base < 0: base = m.sequenceNum.int           # anchor to first observed seq
      let expectSeq = base + recvd
      if m.sequenceNum.int == expectSeq:
        if m.data != "seq " & $recvd: inc mism        # integrity keyed to LOCAL index
        inc recvd
      elif m.sequenceNum.int < expectSeq:
        inc dupes
      else:
        inc gaps                                      # a hole => out-of-order/loss
    svcSleepThread(1_000_000)
  note "pp.pipe recv=$1/$2 dupes=$3 gaps=$4 mism=$5 endedBy=$6" %
    [$recvd, $count, $dupes, $gaps, $mism,
     (if recvd == count: "complete" else: "deadline")]
```

PASS = `recvd == count`, `dupes == 0`, `gaps == 0`, `mism == 0`.

> **Grounding note — DO NOT anchor to sequenceNum 0 (reviewer-caught bug).**
> `Message.sequenceNum` is filled from the *receiving* connection's
> `recvSequenceNum` (src/netty.nim:132/154), which is **cumulative over the whole
> connection's life and never reset per phase**. By the time B2 runs, this same
> connection has already received 3 echoes (Phase A) + 300 (B1), so the first
> pipelined echo arrives with `sequenceNum ≈ 303`, **not 0**. An `expected = 0`
> check would mis-book every message as a gap and every integrity compare
> (`"seq 0" != "seq 303"`) as a mismatch — a total **false FAIL on healthy
> netty**. `recvSequenceNum` is private, so we can't read the base directly:
> capture it from the **first observed** echo (`base`) and key integrity to our
> own 0-based `recvd` index. netty guarantees in-order, no-dup, no-loss delivery
> (`read` ~124; dup drop ~342-355), so any nonzero `dupes`/`gaps`/`mism` is a
> genuine on-device failure.

## Stall detection

Both sub-phases are bounded by `epochTime()` deadlines, so a stall manifests as
`lost`/`recv < count` plus a deadline hit, not a hung device. Record whether the
phase ended by completion or by deadline (`pp.* endedBy=complete|deadline`).

## What to record (→ §05)

- `pp.lockstep ok/total lost rttMs[min/avg/max] endedBy=…`
- `pp.pipe recv/total dupes gaps mism endedBy=…`
- Host corroboration: server `STAT msgs=` should reach ≈ `300 + 500` (+ Phase A)
  by end of run; large divergence means loss the device didn't detect.

## Tuning knobs (set conservatively first run)

- `rounds`/`count`: start 300/500. If solid, a later run can push to thousands.
- Keep pipelined total bytes < `maxInFlight` initially to isolate ordering from
  saturation; a follow-up run can deliberately exceed it (larger payloads) to
  watch `conn.stats.saturated` toggle and confirm the window throttles cleanly.
