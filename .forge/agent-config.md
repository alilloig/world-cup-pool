---
project_domains:
  - sui-dapp
required_subagents:
  - match: "**/*.move"
    subagent_type: sui-pilot
    applies_to: [implementer, reviewer]
  - match: "Move.toml"
    subagent_type: sui-pilot
    applies_to: [implementer]
  - match: "**/*.{ts,tsx}"
    subagent_type: sui-pilot
    applies_to: [implementer]
recommended_agents:
  - subagent_type: sui-pilot
    domain_relevance: high
    suitable_for: [implementer, reviewer]
  - subagent_type: general-purpose
    domain_relevance: medium
    suitable_for: [implementer]
---

# Agent routing — Sui World Cup Office Pool

This is a single-domain **`sui-dapp`** project: a Move 2024 smart-contract
package plus a Next.js / dapp-kit-react frontend talking to it over TS SDK 2.0.
No Walrus, no Seal, no extra CLI tooling domain — domain detection keys off the
Move package (`Move.toml`, `sources/*.move`) and the `@mysten/*` frontend deps.

## Routing decisions

- **Move source (`sources/*.move`, `tests/*.move`, `Move.toml`) — cycles C1–C5.**
  Route every source-touching dispatch (implementer and reviewer) to
  **`sui-pilot`**. It is the doc-first Sui Move 2024 authority: the bundled docs
  at `~/.claude/sui-pilot/.*-docs/` are authoritative over training memory for
  object/ownership choices, `Coin<T>` vs `Balance<T>`, `Clock` usage (immutable
  `&Clock` from `0x6`, test helpers), dynamic-field/`Table` vs `vector`,
  capability/OTW patterns, and the publish/upgrade flow. The
  `sui-move-idioms` reviewer dimension also routes here.

- **Frontend TypeScript (`frontend/**/*.ts`, `*.tsx`) — cycles C6–C8.** Any file
  importing `@mysten/*` must be treated as potentially SDK-1.x; route to
  **`sui-pilot`** so the implementer reads the SDK 2.0 migration index
  (`~/.claude/sui-pilot/.ts-sdk-docs/sui/migrations/sui-2.0/`) and the dapp-kit
  guide before writing transaction-builder or provider code. Plain
  non-`@mysten` React/Next plumbing can fall back to **`general-purpose`**, but
  prefer `sui-pilot` for anything that builds a PTB or reads on-chain state.

- **Integration / deploy / e2e (`scripts/*.sh`, `e2e/*`) — cycles C4, C5, C9.**
  `sui-pilot` for PTB construction and publish/seed scripting; the e2e cycle
  (C9) additionally uses the `chrome-devtools-mcp`, `drive-slush-wallet`, and
  `launch-dev-chrome` skills the orchestrator already has available.

## Notes

- This file is **not hook-enforced** in Option D. The cycle child reads it
  voluntarily to pick `subagent_type` for source-touching dispatches; bake the
  routing into the cycle procedure rather than relying on a PreToolUse hook.
- After Move implementation, the implementer should run the sui-pilot quality
  pass (`move_diagnostics`, then `/move-code-quality`, and `/move-code-review`
  for substantial changes) before the cycle's review stage — consistent with the
  global doc-first workflow.
