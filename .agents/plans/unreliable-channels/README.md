# Unreliable Channels Plan

This plan addresses
`~/.agents/projects/netty/requests/2026-06-09-unreliable-channels-for-kitty.md`.

## Goal

Add two non-reliable delivery modes to netty without touching the Vita or 3DS
socket shims:

- `Unreliable`: single UDP packet, no ack, no retry, no ordering.
- `UnreliableSequenced`: same packet shape plus a latest-wins per-connection
  sequence counter.

Reliable ordered delivery remains the default `send` path and must keep its
existing wire behavior.

## Files

- [00-overview.md](00-overview.md): scope, constraints, and decisions.
- [01-wire-and-state.md](01-wire-and-state.md): packet formats and connection
  state changes.
- [02-api-and-implementation.md](02-api-and-implementation.md): concrete source
  edits in `src/netty.nim`.
- [03-verification.md](03-verification.md): desktop tests and robustness phase.
- [04-task-graph.md](04-task-graph.md): suggested implementation tasks.

## Implementation Order

1. Add channel enum/message surface and packet magics.
2. Add outbound unreliable queues and send flushing.
3. Add receive dispatch for the new packet kinds.
4. Add focused desktop tests.
5. Extend the shared robustness harness with the console phase.
6. Run desktop verification, then re-run the robustness suite on one console.

