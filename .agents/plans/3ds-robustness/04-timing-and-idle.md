# §04 — Phase C (timing sanity) + Phase D (idle / timeout / reconnect)

These two are coupled: netty's timeouts are clock-driven, so validating the clock
(C) and validating the timeout boundary (D) are the same property seen twice. Both
are framed around a **grounded fact**: netty has *no* automatic keepalive.

## Phase C — clock advances at wall-clock rate

netty drives ACK timing (`ackTime = 0.25 s`) and connection timeout
(`connTimeout = 10 s`) off `reactor.time = epochTime()` set each tick. If the 3DS
clock were frozen, too slow, or too fast, the whole reliability layer misbehaves
(resend storms or premature/never timeouts). Earlier analysis confirmed libctru
implements `gettimeofday`/`clock_gettime` for real — Phase C just *confirms it on
device*.

```nim
proc phaseTiming(c: Reactor) =
  var samples: seq[float]
  let t0 = epochTime()
  let m0 = getMonoTime()
  for i in 0 ..< 5:
    svcSleepThread(200_000_000)            # 200 ms
    samples.add epochTime()
  let wall = epochTime() - t0
  let mono = (getMonoTime() - m0).inMilliseconds.float / 1000.0
  # 5 * 200 ms = ~1.0 s expected for both clocks.
  let monotonic = isStrictlyIncreasing(samples)
  note "timing wall=$1s mono=$2s monotonic=$3 (expect ~1.0s)" %
    [fmt1(wall), fmt1(mono), $monotonic]
```

PASS = `monotonic == true` **and** both `wall` and `mono` ≈ 1.0 s (say within
0.5–1.6 s — generous, since `svcSleepThread` accuracy + tick overhead vary). A
frozen clock → `wall ≈ 0`; a wildly wrong rate → far from 1.0 s. Uses **both**
`epochTime()` (the clock netty uses) and `getMonoTime()` (cross-check) — neither
is `reactor.time`, which is private.

## Phase D — idle, timeout boundary, reconnect

> **Design fact that defines the correct assertion:** netty updates
> `conn.lastActiveTime` on *receiving* any packet — data **or ACK** (readParts
> line 347, above the `partMagic` branch) — and times a connection out at
> `lastActiveTime + 10 s` (`timeoutConnections`, lines 399-408). There is **no**
> auto-keepalive. So
> "idle" does **not** mean "stays alive forever" — a silent connection *correctly*
> dies at ~10 s. The test must assert the right thing in three steps.

### D1 — survives under app-level heartbeat (proves no *spurious* timeout)

Send a tiny message every ~3 s for ~18 s (well past the 10 s window); the echoes
keep `lastActiveTime` fresh on both ends. Confirm the connection is **never** in
`deadConnections` during the window.

```nim
proc phaseIdleReconnect(c: Reactor, conn: Connection, ip: string, port: int) =
  # D1: heartbeat survival. Take the Connection ref explicitly — do NOT index
  # c.connections[0]: timeoutConnections mutates that seq (CRITICAL 3), and a
  # positional access can IndexDefect-crash the device mid-run.
  var died = false
  let hbEnd = epochTime() + 18.0
  var nextHb = 0.0
  while epochTime() < hbEnd:
    if epochTime() >= nextHb:
      c.send(conn, "hb"); nextHb = epochTime() + 3.0
    c.tick()
    if c.deadConnections.len > 0: died = true
    svcSleepThread(20_000_000)
  flushReport()                                   # persist before the silent phase
  note "idle.heartbeat survived18s=" & $(not died)
```

PASS = survived (`died == false`). A spurious death here would mean the clock runs
too fast or `lastActiveTime` isn't refreshed on the ds3 recv path.

### D2 — times out at ~10 s when truly silent (proves the timeout fires correctly)

Stop sending; keep ticking; measure how long until the connection appears in
`deadConnections`. Expect ≈ 10 s.

```nim
  # D2: silent timeout boundary. Measure from the connection's OWN last-activity
  # time, NOT from "now": D1's last heartbeat echo landed ~3 s before this point,
  # so anchoring to silentStart would report ~7 s and false-FAIL (CRITICAL 2).
  # conn.lastActiveTime is exported (src/netty.nim:60).
  let base = conn.lastActiveTime           # wall-clock of last received packet
  var timedOutAt = -1.0
  let hardStop = epochTime() + 15.0
  while epochTime() < hardStop:
    c.tick()
    if c.deadConnections.len > 0:
      timedOutAt = epochTime() - base; break
    svcSleepThread(20_000_000)
  note "idle.silentTimeoutS=" & fmt1(timedOutAt) & " (expect ~10)"
```

PASS = `timedOutAt` in ~[9, 12] s. `-1` (never) → clock frozen or timeout logic
broken; a tiny value → clock too fast. This is the **strongest clock-correctness
check** in the suite (it asserts wall-clock *duration* since the last packet, not
just monotonicity). Measuring against `conn.lastActiveTime` (not `silentStart`) is
what makes the ~10 s expectation correct.

### D3 — reconnect after timeout

Open a fresh connection (the old one is dead) and confirm a round trip still
works — proves the socket survives a connection lifecycle and recovery works.

```nim
  # D3: reconnect
  let conn2 = c.connect(ip, port)
  c.send(conn2, "again")
  let got = pump(c, 5.0)
  note "idle.reconnect=" & (if got.len == 1 and got[0] == "again": "PASS" else: "FAIL")
```

PASS = echo of `"again"` received on the new connection.

## Host corroboration

- D1: the server log shows **no** `EVT dead` for the connection during the
  heartbeat window.
- D2: the server logs `EVT dead <addr>` ~10 s after the last `hb` (the host also
  times the client out — both ends agree).
- D3: the server logs a new `EVT new <addr>` (the reconnect) and echoes `"again"`.

## What to record (→ §05)

`timing wall/mono/monotonic`, `idle.heartbeat survived18s`,
`idle.silentTimeoutS`, `idle.reconnect`. The silent-timeout duration is the
headline number — it's the one metric that can only be right if the device clock
is right.
