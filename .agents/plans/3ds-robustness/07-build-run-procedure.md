# §07 — Build / deploy / run / read-back procedure

Concrete steps to execute one robustness run, mirroring the (working) procedure
from the basic converse, plus the result read-back.

## 0. Prereqs (same as the port)

- devkitARM + libctru + `3dsxtool` at `/opt/devkitpro` (present on this machine).
- 3DS with Homebrew Launcher, on the **same WiFi/subnet** as the host.
- Host firewall allows inbound UDP/1999 (was disabled on this machine — confirm).

## 1. Build the robustness client

```sh
scripts/build_3ds.sh examples/client_3ds_robustness.nim
# -> netty_robustness... actually: client_3ds_robustness.3dsx
```

Verify it’s a real 3DSX: `file client_3ds_robustness.3dsx`.

## 2. Deploy to the card + write the server-IP file

With the SD card (`ZELDA`) mounted on the host:

```sh
HOSTIP=$(ipconfig getifaddr en0)                 # e.g. 10.0.0.135
cp client_3ds_robustness.3dsx /Volumes/ZELDA/3ds/netty_robustness.3dsx
printf '%s:1999\n' "$HOSTIP" > /Volumes/ZELDA/netty_server.txt   # §06A
sync
```

Confirm with `shasum` (built vs on-card) as in the converse run. Then
`diskutil eject ZELDA` and move the card to the 3DS.

## 3. Start the host echo server (capture its log)

```sh
nim c -d:release -o:/tmp/netty_robustness_server examples/server_robustness.nim
/tmp/netty_robustness_server | tee /tmp/netty_robustness_server.log
```

`lsof -nP -iUDP:1999` should show it listening on `*:1999`. Leave it running for
the whole device run (it’s the host-side corroboration signal).

## 4. Run on the 3DS

Launch `netty_robustness` from the Homebrew Launcher (WiFi connected). It runs the
phases unattended (~1–2 min total: large-message + 300 lock-step + 500 pipelined +
~33 s of timing/idle), printing progress to the top screen, then parks on the
report and waits for **START**. Watch for any `FAIL` line on screen.

## 5. Read back both signals

- Press START to exit, eject the card from the 3DS, remount on the host:
  ```sh
  cat /Volumes/ZELDA/netty_robustness.txt
  ```
- Compare against `/tmp/netty_robustness_server.log` per the §05 table
  (largest=4096, msg totals, dead-event timing, reconnect).

## 6. Record the verdict

Append a "Robustness (§07)" section to
`.agents/plans/3ds-support/RESULTS.md` with the actual numbers and PASS/FAIL per
phase, citing both the device file and the server log. Flip the four §07 items
from "pending" to their result.

## Triage map (robustness-specific)

| Symptom | Likely cause | Where |
|---|---|---|
| Hangs in Phase A on the 4 KB message | a part lost and never resent (ACK/resend on SOCU) | §02; check `pump` timeout fired |
| `large.*` first-diff at a 492-multiple | reassembly order bug on device | §02 |
| `pp.pipe gaps>0` | out-of-order/loss under window pressure | §03; lower `count`, inspect `conn.stats.saturated` |
| `pp.lockstep lost>0` but pipe ok | per-round timeout too tight for WiFi RTT | §03; raise `pump` timeout |
| `timing wall≈0` or `monotonic=false` | clock frozen (librt stub shadow?) | §04/§04-port; should not happen (libctru-backed) |
| `idle.silentTimeoutS=-1` | timeout never fires → clock not advancing | §04 |
| `idle.silentTimeoutS≪10` | clock too fast | §04 |
| Report file missing | sdmc write failed | §05; check screen for "REPORT WRITE FAILED" |
| Device PASS but host log short | undetected loss | §05 two-signal rule → FAIL |

## Re-running with heavier load (optional follow-up)

Once a clean PASS lands, a second run can push `rounds`/`count` to thousands and
send pipelined payloads that exceed `maxInFlight` to watch flow-control throttle.
Keep the first run at the conservative defaults so a PASS is unambiguous.
