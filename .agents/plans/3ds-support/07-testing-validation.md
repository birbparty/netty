# §07 — Testing & validation (honesty about what proves what)

Two distinct bars. Don't let the first masquerade as the second.

## Bar 1 — compile + link gate (automatable)

- `scripts/build_3ds.sh examples/client_3ds.nim` produces `client_3ds.3dsx`.
- On a host **without** devkitARM the script skips and exits 0 (so it's safe in CI);
  on **this** machine it builds for real.
- Plus the unchanged desktop gate: `nimble test` stays green and
  `nim check src/netty.nim` exits 0 (the `when defined(ds3)` branches must not
  perturb the desktop build).
- **What this proves:** netty's source + socket FFI cross-compiles and links
  against libctru. **What it does NOT prove:** that sockets actually move bytes.
  A clean link with stub libs can still fault at runtime (§02/§04 caveats).

## Bar 2 — the converse (manual, on hardware)

The real criterion: 3DS client ↔ server-on-this-machine over WiFi.

### Why not an emulator

Citra / Azahar historically **do not emulate the SOC (`soc:`) service**, so
`socInit` and every socket call fail (or no-op) under emulation. Do not claim the
port "works" because it ran in an emulator — the emulator can validate gfx/apt/
console and that the ELF boots, but **not** the network round-trip. State this
plainly in the verify README. (If a given Azahar build *has* added SOC + host
networking, treat a passing emulator run as a bonus signal, not the gate.)

### Hardware procedure

1. On this machine: `nim c examples/server_lan.nim && ./server_lan`
   (binds `0.0.0.0:1999`). Note the LAN IP: `ipconfig getifaddr en0`.
2. Allow inbound UDP/1999 through the macOS firewall to the server binary
   (first-run prompt, or add it manually). Same WiFi/subnet, no client isolation.
3. Set `ServerIp` in `examples/client_3ds.nim` to that LAN IP; rebuild the `.3dsx`.
4. Launch the `.3dsx` on the 3DS (Homebrew Launcher from SD card, or
   `3dslink client_3ds.3dsx` over the network to the loader).
5. **PASS** when: the 3DS top screen shows `REPLY: you said:hi` **and** the server
   console logs `GOT: hi from <3ds-ip>:<port>`. Both directions required — a
   one-way send isn't a converse.

### What to capture as evidence

- Server-side stdout (the `GOT:` line with the 3DS's address) — copy/paste.
- A photo/screenshot of the 3DS top screen showing `REPLY: you said:hi`.
- Record these in `.agents/plans/3ds-support/RESULTS.md` (create on completion,
  mirroring configy's `RESULTS.md` convention) with PASS/FAIL per bar.

## Robustness checks once the basic converse passes

Exercise netty's reliability layer over a real (lossy) WiFi link, not just one
packet:

- **Large message** (forces fragmentation — netty splits at `maxUdpPacket`,
  `src/netty.nim:159`; the default payload cap is `defaultMaxUdpPacket = 508 - 16
  = 492` bytes, *not* 512): send a multi-KB string, confirm intact reassembly on
  the receiver. This stresses the part path + ACK/resend over WiFi. 492 B is well
  under any WiFi MTU, so there is no IP-fragmentation pitfall — this exercises
  netty's *own* fragmentation, not the link's.
- **Sustained exchange:** a counter ping-pong for N seconds; confirm no stall, no
  duplicate/out-of-order delivery (netty guarantees in-order; verify it holds on
  device).
- **Timing sanity:** `epochTime()`/`getMonoTime()` are backed by real libctru
  implementations (verified — §02), so this is a confirm-on-hardware check, not a
  suspected break: log a few `reactor.time` values and confirm they advance. (If
  they don't, suspect the `librt.a` stub shadowing — §04.)
- **Idle/reconnect:** let it sit past nothing-to-send, confirm the connection
  doesn't spuriously hit `connTimeout` (10 s, `src/netty.nim`) while idle-but-alive
  (netty's keepalive/punch behaviour over real latency).

## Failure-triage quick map

| Symptom | Likely cause | Doc |
|---|---|---|
| Compile error: `SOCK_CLOEXEC` undeclared | Nim `createNativeSocket` on arm/linux | §02 (direct `socket()` FFI) |
| Link error: undefined `dlopen`/`__errno`/`clock_*` | missing libdl/librt stub / lib order | §04, §01 |
| Builds, but `socInit`/sockets fail | network not up — `acInit`/WiFi not associated | §02 |
| `socket()` returns -1 at runtime | nonzero protocol (`IPPROTO_UDP`) rejected by SOCU | §02 (protocol `0`) |
| Reactor raises at construction | `bindAddr`→`getAddrInfo` on 3DS | §03 (raw `bind` bypass) |
| Packets leave but server sees nothing | wrong IP / firewall / loopback bind / per-send `getAddrInfo` | §06, §03 |
| Crash on `disconnect`/`punchThrough` | `sendMagic` unguarded `getAddrInfo` | §03 |
| Connects then drops after ~10 s | clock frozen (librt stub shadow) → false timeout | §04, §02 |
| Random corruption only at `-Os`/`-O2` | toolchain miscompile | §04/§05 (`--opt:none`) |

## Reporting discipline

Report each bar's result honestly and separately. "The `.3dsx` builds" is Bar 1
only — say so, and don't imply Bar 2 unless the hardware converse actually ran.
If hardware isn't available at implementation time, deliver Bar 1 green and mark
Bar 2 **blocked: needs hardware**, with the exact procedure above ready to run.
