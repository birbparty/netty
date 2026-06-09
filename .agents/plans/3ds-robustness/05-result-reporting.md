# §05 — Result reporting & PASS/FAIL aggregation

Two outputs the host can act on without squinting at the 3DS screen: a
machine-readable file on the SD card, and the host server log. A run is **PASS**
only when both agree.

## On-device artifact — `sdmc:/netty_robustness.txt`

The report is built incrementally and **flushed to the SD card after every
phase** (see §01's `flushReport`/`note`), not written once at the end. The
original "write last" design lost the entire artifact if any later phase
hung/crashed (CRITICAL 3) — and that crash was *reachable* from the §03 bug. With
incremental flush, the file always reflects whatever completed, and the final
`note "OVERALL=…"` is just the last flush:

```nim
const ReportPath = "sdmc:/netty_robustness.txt"
proc flushReport() =
  try: writeFile(ReportPath, report.join("\n") & "\n")
  except CatchableError: discard      # screen still has the data; non-fatal
# note() appends + flushes; the final line is:
note "OVERALL=" & (if allOk: "PASS" else: "FAIL")
```

Writing to `sdmc:/` via Nim `writeFile` rests on the configy "verified on
hardware" claim (libctru sdmc devoptab) — **not** re-verified in this repo (Minor;
see §00). If it fails, the on-screen report is the fallback, and `flushReport`
swallows the error rather than crashing the run.

### File format (key=value lines, easy to grep/parse on the host)

```
target=10.0.0.135:1999
large.500=PASS parts~2
large.1500=PASS parts~4
large.4096=PASS parts~9
pp.lockstep ok=300/300 lost=0 rttMs[min/avg/max]=12.4/28.1/96.3 endedBy=complete
pp.pipe recv=500/500 dupes=0 gaps=0 mism=0 endedBy=complete
timing wall=1.0s mono=1.0s monotonic=true
idle.heartbeat survived18s=true
idle.silentTimeoutS=10.3 (expect ~10)
idle.reconnect=PASS
OVERALL=PASS
```

## PASS/FAIL rollup (`allPhasesPassed`)

A boolean accumulator the phases flip on any failure, so `OVERALL` is mechanical:

| Phase | PASS condition |
|---|---|
| Large message | every `large.<n>=PASS` (all 3 sizes) |
| Lock-step | `ok == rounds && lost == 0` |
| Pipelined | `recv == count && dupes == 0 && gaps == 0 && mism == 0` |
| Timing | `monotonic == true` && `wall` in [0.5, 1.6] s |
| Idle D1 | `survived18s == true` |
| Idle D2 | `silentTimeoutS` in [9, 12] |
| Idle D3 | `reconnect == PASS` |

Track this as a single `var allOk = true`; each phase does `allOk = allOk and …`.

## Host-side corroboration — the second signal

After the device run, cross-check `netty_robustness.txt` against the server log:

| Device claim | Host log must show |
|---|---|
| `large.4096=PASS` | `STAT … largest=4096` |
| `pp.* recv totals` | exact server `TOTAL msgs=N` == device Σ (Phase A + lockstep + pipe) |
| `idle.heartbeat survived18s=true` | **no** `EVT dead` during the heartbeat window |
| `idle.silentTimeoutS≈10` | `EVT dead <addr>` ~10 s after the last `hb` |
| `idle.reconnect=PASS` | a second `EVT new <addr>` then echo |

> **Exact, not approximate (reviewer-caught).** The periodic `STAT msgs=` (every
> 100) never prints the *exact* final count, so an ≈-comparison can hide a few-
> message loss the device didn't detect — defeating the whole point of the second
> signal. The server must also emit an **exact** total on a deterministic trigger:
> print `TOTAL msgs=N bytes=B largest=L` on each `EVT dead` (end of a phase's
> connection) and/or when it receives a sentinel "DONE" message the client sends
> at the very end. Then corroboration is an **equality** check (`device recv ==
> server TOTAL`), not eyeballing. A mismatch is a FAIL to investigate.

If the device says PASS but the host log contradicts it (e.g. device "recv=500"
but host "msgs=420"), that is a **FAIL to investigate** — likely the device
miscounted or the reliability layer dropped data the device didn't notice. Never
record PASS on a single signal.

## Reading the artifact back (host)

After the run, eject the card from the 3DS, remount on the host, and:

```sh
cat /Volumes/ZELDA/netty_robustness.txt
```

(Compare against the captured server stdout.) Record the verdict in
`.agents/plans/3ds-support/RESULTS.md` under a new "Robustness (§07)" section, and
flip the §07 items there from "pending" to PASS/FAIL with the actual numbers.

## Reporting discipline

State results per phase with the real numbers, not "looks good." A timeout or a
host/device disagreement is reported as a failure with its metric, not smoothed
over. If a phase couldn't run (e.g. device hung in Phase C), say it was not
reached — partial coverage is not full coverage.
