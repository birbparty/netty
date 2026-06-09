# §01 — Harness design

Two programs: a **dumb verbatim echo server** on the host, and a **phase-machine
client** on the 3DS that does all the verification and reporting. Keeping the
server dumb (echo only) makes it trivially correct and reusable; the client owns
the logic so the whole test is one artifact to read back.

## The echo server — `examples/server_robustness.nim` (host)

Pure echo + structured logging. No payload parsing (so the client controls the
protocol entirely).

```nim
import netty, os

const Port = 1999
var server = newReactor("0.0.0.0", Port)
echo "ROBUSTNESS-SERVER listening on ", server.address
var totalMsgs, totalBytes, largest: int
while true:
  server.tick()
  for c in server.newConnections: echo "EVT new ", c.address
  for c in server.deadConnections:
    # EXACT total on a deterministic trigger, so the host can equality-check the
    # device's recv count (not just eyeball the periodic STAT). See §05.
    echo "EVT dead ", c.address
    echo "TOTAL msgs=", totalMsgs, " bytes=", totalBytes, " largest=", largest
  for msg in server.messages:
    inc totalMsgs
    totalBytes += msg.data.len
    if msg.data.len > largest: largest = msg.data.len
    server.send(msg.conn, msg.data)          # verbatim echo — no prefix
    # Compact periodic progress (not the authoritative count — TOTAL is):
    if totalMsgs mod 100 == 0 or msg.data.len > 492:
      echo "STAT msgs=", totalMsgs, " bytes=", totalBytes, " largest=", largest
  sleep(1)
```

The `STAT`/`EVT` lines are the host-side corroboration signal (§05). Verbatim echo
is the crux — it lets the client assert `received == sent` byte-for-byte.

## The client — `examples/client_3ds_robustness.nim` (3DS)

A `gfx`/`console` shell (same FFI block as `client_3ds.nim`) running a linear
phase machine. Each phase appends result lines to an in-memory report **and
flushes it to the SD card after each phase** — so a later-phase hang or crash
still leaves a real partial artifact (the original "write once at the end" design
lost everything on a mid-run crash — CRITICAL 3).

Skeleton:

```nim
import netty, std/[times, strutils]
# ... ctru gfx/console/input FFI (copy from examples/client_3ds.nim) ...

const ReportPath = "sdmc:/netty_robustness.txt"
var report: seq[string]

proc flushReport() =
  ## Persist the report-so-far. Called after every phase; failures are non-fatal
  ## (the screen still has the data).
  try: writeFile(ReportPath, report.join("\n") & "\n")
  except CatchableError: discard

proc note(s: string) = report.add s; echo s; flushReport()   # screen + file each line

proc readServer(): (string, int) =
  ## sdmc:/netty_server.txt = "ip" or "ip:port"; fall back to a compiled default.
  try:
    let raw = readFile("sdmc:/netty_server.txt").strip()
    let parts = raw.split(':')
    result = (parts[0], if parts.len > 1: parts[1].parseInt else: 1999)
  except CatchableError:
    result = ("10.0.0.135", 1999)

proc main() =
  gfxInitDefault(); consoleInit(GFX_TOP, nil)
  let (ip, port) = readServer()
  var c = newReactor()
  let conn = c.connect(ip, port)              # hold the ref; never index c.connections[0]
  note "target=" & ip & ":" & $port

  phaseLargeMessage(c, conn)        # §02
  phaseSustained(c, conn)           # §03  (lock-step + pipelined)
  phaseTiming(c)                    # §04
  phaseIdleReconnect(c, conn, ip, port)  # §04 — pass the conn ref, not a position

  note "OVERALL=" & (if allOk: "PASS" else: "FAIL")   # final flush via note()
  # then aptMainLoop until START, so the screen is readable
```

> CRITICAL 3 guard: `phaseIdleReconnect` takes the `Connection` ref explicitly.
> Never write `c.connections[0]` — `timeoutConnections` removes entries from that
> seq, so a positional access can `IndexDefect`-crash the device mid-run. Pass and
> use the `conn` ref captured from `connect`; for the post-timeout reconnect (D3)
> use the new ref `connect` returns. (Note `note()` flushes every line; if SD I/O
> latency is a concern, flush once per phase via `flushReport()` instead and keep
> `note()` screen-only — pick in implementation.)

### Driving netty inside a phase (the tick/await pattern)

netty is poll-based: `send` queues, `tick` flushes/receives, `messages` yields
reassembled inbound. Every phase uses the same bounded await helper so a lost
reply can't hang the device:

```nim
proc pump(c: Reactor, timeoutS = 5.0): seq[string] =
  ## Tick until at least one message arrives or timeout; return their payloads.
  let deadline = epochTime() + timeoutS
  while epochTime() < deadline:
    c.tick()
    if c.messages.len > 0:
      for m in c.messages: result.add m.data
      return
    svcSleepThread(2_000_000)        # 2 ms, via the ctru FFI; keeps WiFi serviced
  # timeout: result stays empty
```

> Grounding note: `pump` uses `epochTime()` (public) — **not** `reactor.time`
> (private). It needs `svcSleepThread` from the ctru FFI; expose it (it already
> exists in `ctru3ds.nim` but is unexported — either export it or re-declare a
> local `{.importc.}` in the example). Decide in implementation; re-declaring
> locally keeps `ctru3ds.nim` focused on the socket layer.

## In-order / no-dup / no-loss detection

The receive side leans on the two exported fields — but **`msg.sequenceNum` is
NOT a per-phase 0-based counter** (see §03's grounding note): it's the connection's
cumulative `recvSequenceNum`, already at ~303 by the pipelined phase. So:

- **Order & loss:** anchor to the **first observed** `msg.sequenceNum` of the
  phase (`base`) and a local 0-based counter `k`; assert each message has
  `msg.sequenceNum == base + k`, then `inc k`. A value above `base+k` = a hole
  (loss/reorder — netty guarantees neither, so it's a real failure); a value below
  = a duplicate. netty's `read`/`combineParts` already drop dupes and enforce
  order, so the run should be a clean `base, base+1, …` — this asserts it holds on
  device.
- **Integrity:** assert each echoed `msg.data` equals the payload **we** sent for
  index `k` (e.g. `"seq " & $k`) — keyed to our own index, never to
  `msg.sequenceNum`.

> Reassembly timing: `read` gates a part on `ackedTime + debug.readLatency <=
> reactor.time` (src/netty.nim:140). The harness never sets `debug.readLatency`
> (default 0), so reassembly is immediate and a completed multi-part message
> appears in `c.messages` in a single tick — `pump` returning on the first tick
> with messages is correct, and this is not a stall source.

## Why a single linear client (not interactive)

The 3DS has two tiny screens and no easy stdin. A linear, self-driving run that
ends by parking in `aptMainLoop` (so the report stays on screen until START) is
the most reliable way to get a complete, readable result — and the `sdmc:/` file
removes any need to transcribe the screen. Phases are ordered cheapest-first so a
mid-run hang still yields partial results (and a partial report file).
