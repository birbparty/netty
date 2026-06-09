# §07 — Testing & validation honesty

Three bars, each proving strictly more than the last. Do not let an earlier green
imply a later one — the same compile ≠ link ≠ run discipline the 3DS plan held.

## Bar 1 — Link gate (CI-able, runs anywhere with VitaSDK)

`scripts/build_vita.sh examples/client_vita.nim` exits 0 and produces
`client_vita.vpk`, with `vita-elf-create` succeeding (relocations present → the
`-Wl,-q` requirement is satisfied). On a machine **without** VitaSDK the script
exits 0 as a graceful no-op (§05), so this never breaks generic CI.

**What it proves:** netty compiles, links against the `sceNet` stubs, and packages
into a loadable module. **What it does NOT prove:** that any byte moves. `sceNetInit`
success, `sceNetSocket`/`sendto`/`recvfrom` behaviour, non-blocking semantics, and
the clock advancing are all runtime facts — Bars 2/3.

## Bar 2 — Vita3K emulator converse (a real improvement over 3DS)

The 3DS converse was **impossible** in the emulator: Azahar does not emulate the
SOC service, so the 3DS validation was hardware-only. **Vita3K has a network
stack**, so the converse *may* run in the emulator — a genuinely stronger
pre-hardware position than the 3DS work had.

Procedure:
1. Run `examples/server_lan.nim` on this machine bound to `0.0.0.0:1999`; allow
   inbound UDP through the host firewall.
2. Load `client_vita.vpk` in Vita3K configured with host networking.
3. PASS (emulator) = screen shows `REPLY: you said:hi` **and** the server logs
   `GOT: hi from <ip>`.

**Honesty caveat — Vita3K is unproven for this and hides two bug classes:**
- Its `sceNet` emulation is **not confirmed** to carry real UDP to a host LAN
  server; if it can't, Bar 2 is inconclusive and you go straight to Bar 3. Record
  the outcome either way — do not assert "Vita3K works" without the server-side log.
- Vita3K **loads modules at the link base**, so it **hides the `-Wl,-q` relocation
  bug** entirely (the vita-debugging journal's hardest-won finding). A Bar-2 pass
  says nothing about whether relocations are correct on a real loader.

So Bar 2 is corroboration, **not** the gold gate.

## Bar 3 — Physical PS Vita converse (the definition of done)

Install `client_vita.vpk` on a homebrew-enabled Vita (HENkaku/h-encore) via
VitaShell, launch the bubble, and confirm the converse by hand:

PASS = the top of the screen shows `REPLY: you said:hi` **while** the host server
logs `GOT: hi from <vita-ip>`. Both directions = a converse.

This retires the two risks Vita3K cannot:
- **The `-Wl,-q` relocation risk** — the real loader relocates off the link base,
  so a missing/incorrect reloc data-aborts here and only here. A clean run is the
  proof the cfg's `-Wl,-q` did its job.
- **Real `sceNet` behaviour** — `sceNetInit` on a 1 MiB pool, `SO_NBIO`
  non-blocking recv returning negatives the way `readParts` expects, and the
  **clock advancing** so ACK/resend (ackTime 0.25 s) and `connTimeout` (10 s)
  behave. Watch a sustained run: if the connection times out at ~10 s despite
  traffic, suspect a stalled `epochTime()`/`librt.a` shadowing (§02/§04), not the
  protocol.

### The FTP hot-swap workflow (from the vita-debugging journal)

Reinstalling a `.vpk` per iteration is slow and flaky. Once the app is installed
once (its `ux0:/app/NETY00001/` dir exists), overwrite `eboot.bin` in place via
VitaShell's FTP server and relaunch from LiveArea — no reinstall:

```bash
# build eboot only, push, verify by hash (the FTP server lacks SIZE), relaunch
python3 scripts/vita_ftp.py --host <vita-ip> push eboot.bin ux0:/app/NETY00001/eboot.bin
python3 scripts/vita_ftp.py --host <vita-ip> pull ux0:/app/NETY00001/eboot.bin /tmp/rb.bin
shasum -a 256 eboot.bin /tmp/rb.bin     # must match
```

(`scripts/vita_ftp.py` can be lifted from raylib-nim-multiplatform if useful.)
Pull `ux0:data/netty_vita_smoke.txt` off the device the same way for a captured
artifact. **Always verify uploads by SHA256 round-trip** — the journal was burned
twice by stale files.

## Robustness follow-ups (after the basic converse, mirror the 3DS robustness plan)

Once Bar 3 passes, the existing `.agents/plans/3ds-robustness` checks (large
message / fragmentation, sustained ping-pong, timing & idle) transfer directly —
the same `examples/robustness_phases.nim` harness, retargeted to a Vita client.
Track separately, like the 3DS robustness plan is separate from 3DS support.

## Recording

Write `.agents/plans/vita-support/RESULTS.md` only **after** runs execute (do not
pre-create it — nothing is proven until it runs). Record: Bar 1/2/3 outcomes; the
resolved Path A/B decision with link evidence; whether Vita3K carried the converse;
the physical-Vita pass with device + firmware version; the on-screen + server-log
evidence; whether the clock advanced under sustained traffic; and the final stub
set (`librt` needed or not). Report honestly — if Bar 2 was inconclusive or a step
was skipped, say so; only claim what was actually exercised.
