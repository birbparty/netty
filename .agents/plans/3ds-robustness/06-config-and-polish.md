# §06 — Config & polish

The three minor items. The first (server IP from a file) is not really optional —
the robustness client must be re-pointable without a rebuild for the test loop to
be practical. The other two are cosmetic.

## A. Server IP via `sdmc:/netty_server.txt` (do this)

Hardcoding the IP means a rebuild+redeploy every time the LAN/IP changes — painful
for an iterative on-device test. Instead read it from the SD card at startup
(implemented in §01's `readServer`), with the compiled constant as fallback:

- File: `sdmc:/netty_server.txt`, contents `10.0.0.135` or `10.0.0.135:1999`.
- The host writes it once when mounting the card (see §07), no rebuild to change.
- Fallback to a compiled default if the file is missing/garbled (so the app still
  runs if someone forgets the file).

Why `sdmc:/` and not romfs: reading `sdmc:/` is the already-proven path (configy,
and our own deploy lives at `sdmc:/3ds/`). A romfs approach would need
`romfsInit()` FFI + a `--romfs` packaging step — more moving parts for no benefit,
since the value (no rebuild) specifically requires an *external* file the host can
edit, which romfs (baked into the .3dsx) is not. **Use `sdmc:/`.**

Apply the same `readServer()` to the existing `examples/client_3ds.nim` too, so
the smoke client also stops hardcoding the IP. Low risk, removes the one wart
called out after the first hardware run.

## B. SMDH icon/metadata (optional, cosmetic)

Without an SMDH the Homebrew Launcher shows the bare filename and a blank icon.
Adding one gives a title/author/icon. It is **purely cosmetic** and must not block
the robustness validation.

Plan, gated on tool availability (check first — don't assume):

```sh
command -v bannertool smdhtool        # whichever is present in /opt/devkitpro/tools/bin
```

- If a tool exists: provide a 48×48 PNG icon (`assets/netty_icon.png`), generate
  `netty.smdh` (title "netty robustness", author, icon), and add an optional
  `--smdh=` to the `3dsxtool` call in `scripts/build_3ds.sh` **only when the smdh
  file exists** (keep the no-SMDH path working — it builds fine today).
- If no tool: skip entirely; note it in the build script comment. Do not add a
  hard dependency on bannertool/smdhtool to the build.

Build-script sketch (additive, backward-compatible):

```sh
SMDH_ARG=()
if [[ -f "$REPO_ROOT/netty.smdh" ]]; then SMDH_ARG=(--smdh="$REPO_ROOT/netty.smdh"); fi
3dsxtool "$OUT_ELF" "$OUT_3DSX" "${SMDH_ARG[@]}"
```

## C. Top-level `README.md` 3DS pointer (do this — trivial)

The repo `README.md` doesn't mention 3DS support; the detail lives in
`verify/ds3/README.md`. Add a short section:

```md
## Nintendo 3DS

netty cross-compiles for the Nintendo 3DS (devkitARM + libctru). See
[verify/ds3/README.md](verify/ds3/README.md) for the build/run procedure and
`.agents/plans/3ds-support/` for the design. Quick start:

    scripts/build_3ds.sh examples/client_3ds.nim     # -> client_3ds.3dsx
    nim c -r examples/server_lan.nim                  # host server on 0.0.0.0:1999
```

Keep it to a few lines + the two links; the deep detail stays in the verify doc.

## Sequencing within this doc

A (IP file) is part of the harness and lands with §01’s client. C (README) is a
one-minute edit, do it anytime. B (SMDH) is last and skippable — only attempt if
the tools are already installed, and never let it gate a PASS.
