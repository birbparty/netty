# 01 - Wire and State

## New Types

Add an exported channel enum:

```nim
type
  Channel* = enum
    Reliable
    Unreliable
    UnreliableSequenced
```

Add `channel*: Channel` to `Message`. Nim object fields default to the enum's
first value, so existing reliable messages remain `Reliable` without requiring
call-site changes.

Define `Message.sequenceNum` semantics for every channel:

- `Reliable`: existing ordered message sequence number.
- `Unreliable`: `0`; no ordering or sequence information is promised.
- `UnreliableSequenced`: the packet's 32-bit unreliable sequence number.

## Packet Magics

Add two protocol magics:

```nim
const
  unreliableMagic = 0xFF55FF22.uint32
  unreliableSequencedMagic = 0xFFAAFF44.uint32
```

The exact values are not special, but keep them non-zero and distinct from all
existing magics.

## Headers

Keep reliable headers unchanged:

```text
partMagic/ackMagic:
  magic:u32 sequenceNum:u32 connId:u32 partNum:u16 numParts:u16 payload
```

Use compact single-packet headers for unreliable traffic:

```text
unreliableMagic:
  magic:u32 connId:u32 payload

unreliableSequencedMagic:
  magic:u32 connId:u32 sequenceNum:u32 payload
```

Define constants for these sizes:

```nim
const
  reliableHeaderSize = 4 + 4 + 4 + 2 + 2
  unreliableHeaderSize = 4 + 4
  unreliableSequencedHeaderSize = 4 + 4 + 4
```

To reduce churn, `headerSize` can remain as an alias for
`reliableHeaderSize` while existing reliable code is migrated carefully.

## Payload Limits

`DebugConfig.maxUdpPacket` currently means reliable payload bytes per part, not
total datagram bytes. Preserve that meaning.

Expose usable payload sizes:

```nim
func maxUnreliablePayload*(reactor: Reactor): int =
  reactor.debug.maxUdpPacket

func maxUnreliableSequencedPayload*(reactor: Reactor): int =
  reactor.debug.maxUdpPacket
```

With the default `maxUdpPacket = 492`, both new channels expose a `492` byte
payload limit. This is intentionally conservative: it matches the request's
per-packet payload budget and avoids making kitty reason about header-size
differences between channels.

## Connection State

Extend `Connection` with:

```nim
sendUnreliableSequenceNum: uint32
recvUnreliableSequenceNum: uint32
recvUnreliableSequencedSet: bool
sendUnreliablePackets: seq[UnreliablePacket]
```

Use a small internal object for queued unreliable sends:

```nim
type
  UnreliablePacket = object
    channel: Channel
    connId: uint32
    sequenceNum: uint32
    data: string
    queuedTime: float64
```

The `recvUnreliableSequencedSet` flag avoids treating sequence 0 as stale before
the first sequenced packet is received.

## Sequence Rule

For `UnreliableSequenced`, receive if either:

- no sequenced packet has been accepted for the connection yet, or
- `packet.sequenceNum > conn.recvUnreliableSequenceNum`.

After accepting, set:

```nim
conn.recvUnreliableSequencedSet = true
conn.recvUnreliableSequenceNum = packet.sequenceNum
```

This implements the requested simple latest-wins rule. Wraparound-aware sequence
comparison is not required by the request and would need a separate design
decision; at 20-30 Hz, `uint32` wrap is multi-year.
