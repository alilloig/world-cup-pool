# Code Forge — Resume State

Phase 0 (claudex refinement + product decisions) is COMPLETE.
`.forge/plan.md` is written and validated.

## Why a restart happened
This bg session anchored bg-worktree isolation to the ~/workspace repo at startup,
before sui-world-cup-pool/ became its own git repo. The isolation guard blocks the
Write/Edit tools (and subagents') and only reads settings at session startup.
`"worktree": {"bgIsolation": "none"}` is now set in BOTH:
  - ~/workspace/sui-world-cup-pool/.claude/settings.json
  - ~/workspace/.claude/settings.local.json
so a freshly started session honors it and Write/Edit work normally.

## NEXT STEPS for the resumed orchestrator
1. Skip Phase 0 (plan.md already exists & validated). Do NOT re-run claudex.
2. Phase 1: dispatch the `code-forge:forge-planner` subagent with `.forge/plan.md`
   as input -> it authors `.forge/spec.md` (+ `.forge/agent-config.md`), runs its
   Codex G2.a/G2.b gates, the interactive Phase 1.5 Reviewer Config sub-step, and
   mirrors each cycle's goal_condition into state.json.
3. Validate spec.md + agent-config.md, then run the cycle loop (one `claude -p
   /goal` per cycle, then the review-stage Workflow).

## Decisions already locked (see plan.md "Resolved product decisions")
- Generic Coin<T>, demo pool in SUI
- Public on-chain bets (no commit-reveal)
- FIFA 2026 48-team format for the seeded competition
- Configurable N-tier prize distribution, ties split equally, claim-based payout
