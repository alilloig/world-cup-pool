# Plan — Sui World Cup Office Pool dapp

> Phase 0 output. Refined via Claude<->Codex iteration (claudex, CONVERGED on v3),
> plus resolved product decisions and confirmed environment. This is the INPUT
> to the forge-planner (Phase 1), which authors spec.md (Vision, Acceptance
> Criteria, Architecture, E2E Tests, Cycle Plan, Reviewer Config).

---

## Confirmed environment (verified Phase 0)

- Working dir sui-world-cup-pool/ is GREENFIELD (empty except .forge/), now its
  own git repo (main branch).
- sui CLI 1.69.2, active env testnet, active address
  0xfa48ce61314393474915fa05cb757810a6b8aab1c3c11b4b1d265b4cdccd9bed.
- pnpm 10.32.1 (use pnpm only — never npm/yarn), node v22.20.0.
- Sui Move edition 2024. Doc-first: bundled docs under ~/.claude/sui-pilot/.*-docs/
  are AUTHORITATIVE over training memory.
- e2e wallet automation tools available: chrome-devtools-mcp, drive-slush-wallet,
  launch-dev-chrome skills.
- Assume TS SDK 2.0 + dapp-kit-react; verify the migration index before writing
  any @mysten/* code.

## Resolved product decisions (Phase 0 clarifications)

1. Prize token: contracts are generic over Coin<T> (entry fee + pot in a
   Balance<T>); the deployed World Cup pool is instantiated with SUI.
2. Bet privacy: PUBLIC on-chain bets (no commit-reveal). Betting closes 60s before
   a round's first kickoff, which bounds late-copying. Office-pool trust model.
3. Competition format for the demo pool: FIFA 2026 — 48 teams, 12 groups of 4.
   Group stage -> top 2 per group (24) + 8 best third-placed -> Round of 32 -> R16
   -> QF -> SF -> Final (+ optional 3rd-place playoff). Contracts stay GENERIC (any
   structure); this is just the seeded competition the frontend exposes.
4. Prize distribution: configurable N-tier set by the PoolCap holder before the
   competition starts (tiers/percentages must sum to 100%, bounded); ties within a
   tier split that tier's combined share equally; CLAIM-BASED payout (winners pull
   funds — avoids mass-transfer gas; residual dust stays claimable).

### Recommended defaults for items NOT explicitly resolved (planner may refine)
- Per-match point weights live in the competition structure (BookieCap-defined),
  increasing by phase. Default schedule: group=1, R32=2, R16=3, QF=5, SF=8,
  Final=13 (3rd-place playoff if present = low). Rationale: weights describe the
  competition, not the pool; "final most rewarding."
- Group->knockout seeding (the hard part): betting on group matches is 1X2, but
  ranking the 48-team group stage with FIFA tiebreakers (points -> goal diff ->
  goals for -> ...) is NOT fully derivable from 1X2 outcomes. RECOMMENDED design:
  the PoolCap holder, when submitting the final group-stage results, also submits
  the resolved Round-of-32 seeding (the ordered qualified teams) as the group
  phase's "result"; pure knockout rounds (R32->Final) then auto-populate
  DETERMINISTICALLY from match winners via bracket references defined at
  competition creation ("winner of match N" -> next-round slot). This keeps
  knockout auto-population trustless without forcing full FIFA tiebreak math
  on-chain. Planner should confirm vs. an alternative where group matches store
  scores and standings are computed on-chain.
- Knockout draws: betting is winner-only (no tie). The actual advancing team
  (after ET/penalties) is whatever the PoolCap holder submits as the match winner;
  that determines both scoring and next-round population.
- Upgrade policy: standard upgradeable package (keep UpgradeCap); structs carry a
  version field. Testnet redeploys are cheap.
- v1 non-goals: no Walrus/Seal, no on-chain FIFA tiebreak engine, no multi-pool
  frontend, no secondary markets, no automated oracle for results (results are
  admin-submitted by design).

---

## Refined planning prompt (converged v3) — for the forge-planner

You are authoring the spec + cycle plan for a GREENFIELD Sui dapp. Investigate
first (confirm initial state already done above; doc-ground via Glob/Grep over
~/.claude/sui-pilot/.*-docs/), analyze, then produce a cycle-decomposable spec.
The plan must be executable by a multi-agent TDD build system ("code-forge") that
runs ONE cycle at a time, each gated by a concrete, testable goal condition.
Front-load contract cycles (buildable/testable via sui move test), then deploy to
testnet, then frontend, then e2e.

### Required doc-grounding (cite which corpus informs each key choice)
Sui object model & ownership (shared vs owned); capabilities/witness/OTW; Coin<T>
vs Balance<T>; dynamic fields vs Table/Bag vs vector; on-chain time via Clock;
events & indexing; Move 2024 module/package organization; TS SDK 2.0 +
dapp-kit-react; localnet/testnet publishing.

### Product/domain (contracts GENERIC; frontend scoped to ONE pool)
- BookieCap holder creates Competitions: structure, phases/rounds, participating
  teams, match dates, per-match point weights.
- Anyone creates a Pool over a Competition; creator receives a PoolCap.
- Before the competition starts, PoolCap holder can: set entry fee, set the N-tier
  prize distribution, enter + submit match results.
- Participants register (pay entry fee, escrowed in pool Balance<T>) and bet per
  match: group phase = 1X2 (home/tie/away); eliminatory + final = winner only.
- Round gating: bets for round N open only after round N-1 results are submitted
  (submission populates teams advancing into round N), and close exactly 60s
  before round N's first kickoff. Clock-based gating + a round state machine.
- Scoring: per-match weight; group lowest, eliminatory progressively higher, final
  highest. Final standings rank participants by total points.
- Prize distribution: configurable N-tier (sums to 100%), ties split equally,
  claim-based, once the competition concludes.
- Frontend deliberately exposes only the single "Sui World Cup Office Pool"
  (created post-deploy) with a modern, high-quality UI evoking fantasy-league
  products.

### Spec must include (forge-planner template blocks)
Vision; Acceptance Criteria; Architecture (object/ownership topology — shared Pool
vs fragmented; per-user owned bet objects vs pool-owned collections; dynamic
fields vs Table; single Move package vs split modules; push-on-finalize vs
claim-based payout — recommend each with reasons); E2E Tests; Cycle Plan (ordered,
self-contained cycles each with deliverable + files touched + verification cmd/
observable check); Reviewer Config.

### Edge cases the spec/tests MUST cover
First-round opening condition; knockout-cannot-tie encoding; incorrect/duplicate
result submission + resubmission/amendment policy; round with no populated teams;
behavior exactly at kickoff-60s; tied final standings (tier split); prize
rounding dust; unclaimed prizes; post-lock config-change attempts (rejected);
unauthorized admin actions (wrong cap); shared-object write contention on the Pool;
entry-fee escrow accounting; can't bet twice on same match; can't bet before
register.

### Testing & validation ladder (distinct stages)
1. Package-level Move tests via sui move test (with a test Clock) — boundary tests
   for round open/close, kickoff-60s, late bets, auto-population, scoring, N-tier
   prize rounding, tied standings, unauthorized actions, duplicate results.
2. Localnet integration validation (publish to a local node, PTB-drive a full
   competition lifecycle).
3. Testnet publish — record package ID + shared object IDs (BookieCap, the created
   Competition + Pool) into frontend config.
4. Frontend integration against testnet IDs (dapp-kit-react reads/writes).
5. Full e2e via chrome-devtools-mcp driving the dapp + drive-slush-wallet approving
   Slush popups (launch-dev-chrome first if 9222 down): connect wallet -> register
   -> place bets -> (admin) submit results -> next round populates -> finalize ->
   claim prize.

### Rollout/regression risks to note (+ mitigations)
Upgrade policy; shared-Pool congestion/gas; time-gating correctness; payout
rounding leftovers; package/object-ID misconfig between testnet and frontend;
localnet<->testnet mismatch; faucet/gas on testnet; wallet-automation flakiness.

Behavior: prefer bundled docs over memory; AskUserQuestion only for underivable
decision-relevant gaps; produce a cycle-decomposable, execution-ready spec; no
code in the planning phase.
