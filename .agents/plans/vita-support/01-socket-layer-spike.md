# §01 — Socket-layer spike (GATING)

Front-load **all** the socket risk into one empirical step before any production
code, exactly as `verify/ds3/spike.nim` did for 3DS. The spike answers one
question that shapes everything downstream:

> When netty's socket calls are compiled **and linked** against VitaSDK, what
> breaks — and does the newlib BSD socket layer (Path A) actually link and run,
> or must we go to direct `sceNet*` FFI (Path B)?

## Why a spike, and why the *link* step is the discriminator

The reference Vita ports proved the toolchain but never opened a socket, so the
socket surface is unproven. Three independent gates, and they fail differently —
do not let an earlier green imply a later one:

1. **Compile.** Nim's `net`/`nativesockets` lower to C against `sys/socket.h`.
   Expect a small fixup surface like 3DS's `-DAF_UNIX=1` (enumerate it; don't
   pre-guess). A green compile proves **nothing** about Path A.
2. **Link.** This is the **A/B discriminator.** The BSD symbols (`socket`, `bind`,
   `sendto`, `recvfrom`, `getaddrinfo`) may be undefined at link, or resolve only
   to the `SceNetPsForSyscalls_stub` compat shims. If they link cleanly → Path A is
   *possible*. If they don't → **Path B** (the realistic leaning).
3. **Run.** Even a clean link can move zero bytes until `sceNetInit` has run, and
   `getaddrinfo`/`fcntl` may be incomplete. Runtime is **hardware/Vita3K-gated**
   (§07) — the spike on this dev machine cannot reach it.

## What the spike builds

Create `verify/vita/spike.nim` mirroring the socket sites in `src/netty.nim`
(`newReactor` ≈495–526, `rawSend` ≈454, `readParts` ≈284). It does **not** need
netty's full reliability layer — just the OS-coupling calls, twice:

- **Path A probe** — the desktop calls verbatim under `--os:linux`:
  `newSocket(AF_INET, SOCK_DGRAM, IPPROTO_UDP, buffered=false)`,
  `getFd().setBlocking(false)`, `bindAddr`, `sendTo`, `recvFrom`, `getLocalAddr`.
  Compile, then **attempt to link** against the VitaSDK `Sce*_stub` set.
- **Path B probe** — the `sceNet` calls from §02/§03:
  `sceSysmoduleLoadModule`, `sceNetInit`, `sceNetCtlInit`, `sceNetSocket`,
  `sceNetSetsockopt(SO_NBIO)`, `sceNetBind`, `sceNetSendto`, `sceNetRecvfrom`,
  building a `SceNetSockaddrIn` via `sceNetInetPton`/`sceNetHtons`. Compile + link.

Both probes only need to reach a successful `vita-elf-create` (the strongest
non-hardware `-Wl,-q` signal — see §04) to count as "links".

## Spike procedure

```bash
export VITASDK=/usr/local/vitasdk; export PATH="$VITASDK/bin:$PATH"
cd verify/vita
# 1. Path A: does the BSD socket surface even compile?
nim c --compileOnly -d:vita --os:linux --cpu:arm spike_bsd.nim 2>&1 | tee compile_bsd.log
# 2. Path A: does it LINK? (the discriminator)
nim c -d:vita -d:release spike_bsd.nim 2>&1 | tee link_bsd.log || true
# 3. Path B: sceNet FFI compile + link
nim c -d:vita -d:release spike_scenet.nim 2>&1 | tee link_scenet.log
# 4. If a spike binary links, package it to confirm vita-elf-create accepts it
vita-elf-create verify/vita/spike_scenet spike.velf
```

Run each as a **separate, individually-checked** command (no `&&` chain) so a
mid-step failure is not masked — the same shell hygiene the 3DS spike used.

## What the spike must output

Write `verify/vita/SPIKE-RESULTS.md` recording, authoritatively:

1. **The A/B verdict** — does the BSD path link? If yes, does a trivial
   `sceNetInit`-less `socket()` even return a non-error fd at *compile/link* level?
   State the chosen path with the link evidence that decided it.
2. **The exact compile fixups** — every undefined macro/symbol and how resolved
   (the Vita analogue of `-DAF_UNIX=1`), as `--passC` lines for §04.
3. **The authoritative `--passL` list** — the minimal `Sce*_stub` set that links a
   netty socket binary. Start from raylib-nim-multiplatform's `nim_vita.cfg`
   (`-lSceNet_stub -lSceNetCtl_stub -lSceSysmodule_stub …`) and **trim to what
   netty actually needs** (no graphics stubs in core; the example adds its own).
4. **The required stub set** — does the import chain pull `-lrt`? (`std/os`→`times`).
   If so, §04 needs an empty `librt.a`. Confirm `libdl.a` resolves against the SDK
   (no stub needed) — the opposite of 3DS.
5. **Whether `setBlocking(false)` compiles/links** on Path A (if A survives), or
   confirm Path B uses `sceNetSetsockopt(SO_NBIO)` instead.

## Honesty note (carry the 3DS discipline forward)

This dev machine can only verify **compile + link**. Whether `sceNetInit` succeeds,
whether `sceNetSocket` returns a usable fd, whether `sceNetRecvfrom` signals
"nothing to read" the way netty's `readParts` expects (a negative return →
`break`), and whether the clock advances are all **runtime** facts proven only on
Vita3K/hardware (§07). A green spike proves the build, **not** the network — do not
let it imply otherwise in any downstream doc or RESULTS file.
