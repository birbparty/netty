# §08 — Task graph

Suggested `bd` breakdown. The harness (server + client + IP-file read) is the
gating build work; the four phases can be implemented in one client but are listed
separately so a partial client (Phase A only) is still a shippable on-device test.
`bd dep add CHILD PARENT` — child blocked until parent closes.

```bash
# --- Harness (gating) ---
SRV=$(bd create "Add examples/server_robustness.nim (verbatim echo + STAT/EVT/TOTAL log)" \
  -d "Per 01. newReactor(0.0.0.0,1999); echo msg.data verbatim (no prefix); log EVT new/dead, periodic STAT, and EXACT 'TOTAL msgs=N bytes=B largest=L' on EVT dead (deterministic trigger for equality corroboration). Host-side second signal." \
  -p 1 -l impl -t feature --silent)

CLI=$(bd create "Add examples/client_3ds_robustness.nim phase-machine shell" \
  -d "Per 01. gfx/console FFI shell (copy from client_3ds.nim); readServer() from sdmc:/netty_server.txt w/ compiled fallback; pump(timeout) await helper using epochTime()+svcSleepThread; note()->report+screen; main() runs phases then parks in aptMainLoop until START." \
  -p 0 -l impl -t feature --silent)

IPFILE=$(bd create "Read server IP from sdmc:/netty_server.txt in both clients" \
  -d "Per 06A. readServer() parses 'ip' or 'ip:port'; fallback to compiled default on missing/garbled. Apply to client_3ds.nim too (drop the hardcode)." \
  -p 1 -l impl -t feature --silent)

# --- Phases (in the one client) ---
PA=$(bd create "Phase A: large-message fragmentation round-trip" \
  -d "Per 02. makePayload(n) position-dependent pattern; send 500/1500/4096 B; verify echo==sent byte-for-byte; firstDiffIndex on mismatch; record large.<n>=PASS|FAIL + part count." \
  -p 0 -l testing -t task --silent)

PB=$(bd create "Phase B: sustained ping-pong (lock-step + pipelined)" \
  -d "Per 03. B1 lock-step 300 rounds (compares echo CONTENT, not seq), RTT min/avg/max, lost=0. B2 pipelined 500 msgs: anchor order to first observed msg.sequenceNum (base) + local index k (NOT 0 — recvSequenceNum is ~303 by now), dupes/gaps/mism=0, integrity data=='seq <k>'. Bounded by epochTime() deadlines." \
  -p 0 -l testing -t task --silent)

PC=$(bd create "Phase C: clock-advance sanity" \
  -d "Per 04. Sample epochTime() across 5x200ms sleeps; compare epochTime() wall and getMonoTime() to ~1.0s; assert strictly increasing. NOTE: reactor.time is private — use epochTime()/getMonoTime()." \
  -p 1 -l testing -t task --silent)

PD=$(bd create "Phase D: idle survival + ~10s timeout + reconnect" \
  -d "Per 04. Pass the Connection ref (never index c.connections[0] — timeouts mutate it, IndexDefect risk). D1 heartbeat every 3s for 18s -> no deadConnections. D2 go silent, measure timeout as epochTime()-conn.lastActiveTime (NOT silentStart, which gives ~7s false-FAIL); expect ~10s. D3 reconnect, echo 'again'. netty has NO auto-keepalive." \
  -p 0 -l testing -t task --silent)

# --- Reporting ---
REP=$(bd create "Result file + PASS/FAIL rollup + host corroboration" \
  -d "Per 05. INCREMENTAL flush sdmc:/netty_robustness.txt after each phase (not once at end — crash-safe); key=value lines + OVERALL=; allOk accumulator per phase table. Server prints EXACT 'TOTAL msgs=N' on EVT dead; host cross-check is equality (device recv == TOTAL), not approximate STAT. Two-signal rule: device+host must agree." \
  -p 1 -l testing -t task --silent)

# --- Polish ---
DOC=$(bd create "README 3DS pointer + record §07 results" \
  -d "Per 06C/05. Add 3DS section to top-level README.md linking verify/ds3/README.md. After the run, add Robustness(§07) section to .agents/plans/3ds-support/RESULTS.md with real numbers." \
  -p 2 -l docs -t task --silent)

SMDH=$(bd create "Optional SMDH icon (cosmetic, tool-gated)" \
  -d "Per 06B. Only if bannertool/smdhtool present: 48x48 icon -> netty.smdh; build_3ds.sh adds --smdh ONLY when netty.smdh exists (keep no-SMDH path working). Never gate a PASS on this." \
  -p 3 -l cleanup -t chore --silent)

# --- The on-device run (the deliverable) ---
RUN=$(bd create "Execute robustness run on hardware; record verdict" \
  -d "Per 07. Build+deploy client + netty_server.txt; run server_robustness on host; launch on 3DS; read back sdmc:/netty_robustness.txt and cross-check server log; record PASS/FAIL in RESULTS.md." \
  -p 0 -l testing -t task --silent)

# --- Dependencies ---
bd dep add $CLI $IPFILE
bd dep add $PA  $CLI
bd dep add $PA  $SRV
bd dep add $PB  $CLI
bd dep add $PB  $SRV
bd dep add $PC  $CLI
bd dep add $PD  $CLI
bd dep add $PD  $SRV
bd dep add $REP $PA
bd dep add $REP $PB
bd dep add $REP $PC
bd dep add $REP $PD
bd dep add $RUN $REP
```

## Critical path

`IPFILE → CLI → {PA,PB,PC,PD} → REP → RUN`, with `SRV` feeding the phases. `DOC`
is independent; `SMDH` is optional and off the critical path.

## Effort shape

- **Largest:** `CLI` (the phase-machine + FFI + pump/await), `RUN` (hardware +
  read-back logistics).
- **Mechanical:** `SRV`, `IPFILE`, `DOC`.
- **Skippable:** `SMDH`.
- A minimal first deliverable = `IPFILE + CLI + SRV + PA + REP + RUN` (large-msg
  only); B/C/D layer in without re-architecting the client.
