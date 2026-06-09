# §02 — Phase A: large message (fragmentation + reassembly)

## What it proves

A message larger than one UDP datagram (`defaultMaxUdpPacket = 492` B) forces
netty to split it into `Part`s (`divideAndSend`, src/netty.nim:159), send/ACK each
with retransmission, and reassemble in order on the receiver (`read`/
`combineParts`). Over real WiFi this is the first time that multi-part path runs
on device. The echo makes it a **round trip**: client → (fragment) → server →
(reassemble, echo, re-fragment) → client → (reassemble) → compare.

## Payload

Use a deterministic, self-checking payload so any corruption is detectable and
located, not just "lengths differ":

```nim
proc makePayload(n: int): string =
  result = newString(n)
  for i in 0 ..< n:
    result[i] = char((i * 31 + 7) and 0xFF)   # position-dependent pattern
```

Sizes to send (each a separate round trip), chosen to cross part boundaries:

| Size (B) | ~Parts (492 B each) | Why |
|---|---|---|
| 500 | 2 | just over one datagram (boundary) |
| 1500 | 4 | typical "big" game message |
| 4096 | 9 | clearly multi-part, still < `maxInFlight` (25 KB) |

(Keep the largest well under `maxInFlight = 25_000` so Phase A tests
fragmentation, not saturation — saturation is Phase B's pipelined sub-test.)

## Procedure

```nim
proc phaseLargeMessage(c: Reactor, conn: Connection) =
  for n in [500, 1500, 4096]:
    let sent = makePayload(n)
    c.send(conn, sent)
    let got = pump(c, timeoutS = 8.0)        # bigger payloads, more RTTs
    if got.len == 1 and got[0] == sent:
      note "large.$1=PASS parts~$2" % [$n, $((n + 491) div 492)]
    elif got.len == 0:
      note "large.$1=FAIL timeout" % [$n]
    else:
      let g = got[0]
      note "large.$1=FAIL len=$2 firstDiff=$3" %
        [$n, $g.len, $firstDiffIndex(sent, g)]
```

`firstDiffIndex` returns the first mismatching byte offset (or -1) — turns a
failure into a diagnosable one (truncation vs corruption vs wrong length).

## What to record (→ §05 report)

- `large.<size>=PASS|FAIL` per size, with part count on pass.
- On failure: timeout vs length-mismatch vs first-diff offset.
- Total bytes round-tripped in this phase (host `STAT largest=` should match the
  4096 figure — the two-signal check).

## Host corroboration

`server_robustness.nim` logs `STAT ... largest=4096` once the 4 KB message is
echoed. Device "large.4096=PASS" **and** host "largest=4096" together = real PASS.
If the device claims PASS but the host never logged a 4096 message, the echo path
or reassembly is wrong — investigate, don't pass.

## Failure modes this catches

- **Reassembly order bug on device** → first-diff offset at a part boundary
  (multiple of 492).
- **Lost part never retransmitted** (ACK/resend broken on SOCU) → timeout.
- **Truncation** (e.g. a recv buffer sized wrong in `recvFrom3ds`) → `len < n`.
  Note: `recvFrom3ds` reads up to `maxUdpPacket + headerSize` per datagram, so
  each *part* fits; this phase confirms that holds across many parts.
