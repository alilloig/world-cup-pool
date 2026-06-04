# Sui World Cup Office Pool dapp

> code-forge Option D spec — authored by `forge-planner` in Phase 1.
> Consumed by the outer `/goal` orchestrator and per-cycle child sessions.
> Greenfield Sui Move 2024 package + Next.js / dapp-kit-react frontend.

## Vision

A trustless office-pool dapp where colleagues bet real `Coin<T>` on the
outcomes of a tournament (the seeded demo is FIFA 2026: 48 teams, 12 groups
of 4, group stage through final). The on-chain contracts are GENERIC over any
competition structure and any `Coin<T>`; the shipped frontend exposes a single
SUI-denominated "Sui World Cup Office Pool" with a polished, fantasy-league-style
UI. Participants register by paying an entry fee escrowed in the pool, bet per
match (1X2 in the group stage, winner-only in knockouts), accrue weighted points
as an admin submits real-world results, and claim a configurable tiered share of
the pot once the competition concludes. The proof of concept demonstrates
clock-gated betting windows, a round state machine, deterministic knockout
bracket population, fair tiered/tie-split prize math, and a claim-based payout
that avoids mass-transfer gas.

## Target Users

- **Pool participants (bettors)** — colleagues who want a low-stakes, transparent
  betting game; they care that bets, escrow, scoring, and payouts are all
  verifiable on-chain and that nobody (not even the organizer) can quietly
  rewrite the rules after betting opens.
- **Pool organizer (PoolCap holder / admin)** — the person who creates the pool
  over a competition, sets the entry fee and prize tiers before kickoff, and
  submits real-world match results; they care that admin powers are clearly
  capability-gated and that the lifecycle is hard to misuse.
- **Competition author (BookieCap holder)** — defines the reusable competition
  template (teams, phases, rounds, match schedule, point weights, bracket
  references); they care that the structure is expressive enough for FIFA 2026
  yet generic.

## Acceptance Criteria

- **AC-001** — A BookieCap holder can create a Competition object that encodes
  teams, ordered phases/rounds, each match (its round, the slots/teams it
  involves, its kickoff timestamp, its point weight), and the knockout bracket
  references ("winner of match N feeds slot S of match M"). The Competition is a
  reusable on-chain template independent of any pool, frozen after creation.
- **AC-002** — Anyone can create a Pool over an existing Competition for a chosen
  `Coin<T>`; the creator receives a PoolCap object that is the sole authority for
  that pool's admin actions. The PoolCap is bound to its Pool by stored ID.
- **AC-003** — While the pool is in its `Configuring` state — i.e. before the
  PoolCap holder activates round 1 / opens the first betting window — and only
  then, the PoolCap holder can set the entry fee and the N-tier prize
  distribution. The number of tiers is bounded (1 ≤ N ≤ a small named
  `MAX_TIERS` constant); tier shares are expressed in basis points that sum to
  exactly 10_000 (100%). Once round 1 is activated the pool leaves `Configuring`
  and any later set-fee or set-distribution call is rejected.
- **AC-004** — A participant can register by paying exactly the entry fee in
  `Coin<T>`; the fee is escrowed in the pool's `Balance<T>` pot and the pool's
  participant accounting is updated. Registering twice from the same address is
  rejected; the escrowed total always equals entry_fee × registered_participants.
- **AC-005** — A registered participant can place exactly one bet per match while
  that match's round window is open: a 1X2 selection (home/draw/away) for group
  matches, a winner-only selection for knockout matches. A second bet on the same
  match, a bet by an unregistered address, a draw selection on a knockout match,
  and a bet outside the open window are all rejected.
- **AC-006** — Round 1's window opens only when the PoolCap holder activates the
  pool (which also locks config, AC-003); round N>1 opens only after round N-1's
  results have been submitted. A round's window closes exactly 60 seconds before
  the earliest kickoff among that round's matches, measured against the on-chain
  `Clock`. A bet at or after (first_kickoff − 60s) is rejected; a bet strictly
  before it is accepted. Betting on a round that exists but has no populated teams
  yet (still `Locked`) is rejected.
- **AC-007** — The PoolCap holder, and only the PoolCap holder, can submit results
  for the currently-open round. Submitting group-stage results also supplies the
  resolved next-round seeding as an explicit ordered list of qualified teams (used
  to populate the first knockout round's slots); pure knockout rounds auto-populate
  their match slots deterministically from the submitted match winners via the
  competition's bracket references. Submission for a round whose prerequisite round
  is unresolved, a wrong-cap caller, a malformed result set (wrong match count /
  invalid winner), or a re-submission for an already-`Resolved` round are all
  rejected — results are write-once per round (no amendment in v1).
- **AC-008** — Each correctly predicted match awards the participant that match's
  point weight (defaults increasing by phase: group=1, R32=2, R16=3, QF=5, SF=8,
  Final=13); incorrect or absent predictions award zero. A participant's total is
  the sum of awarded weights across all resolved matches.
- **AC-009** — Once every round is `Resolved`, the PoolCap holder concludes the
  competition; final standings rank participants by total points. The pot is
  allocated across the configured tiers; participants tied within a tier split that
  tier's combined share equally. Allocation never exceeds the pot. Integer-division
  rounding leftovers (dust) are not lost: they remain in the pot's `Balance<T>` and
  stay claimable (see AC-010), never silently burned.
- **AC-010** — Payout is claim-based: a participant whose final rank lands in a
  funded tier can pull their computed share from the pot exactly once, as `Coin<T>`
  into their wallet. A double-claim, a claim by a non-winning participant, and a
  claim before the competition concludes are all rejected. Unclaimed shares (and
  rounding dust) stay claimable in the pot indefinitely; nothing forces a sweep.
- **AC-011** — The package is publishable to localnet and testnet, retains its
  UpgradeCap (standard upgradeable policy), and its key structs carry a version
  field. Publishing records the package ID and the shared/owned object IDs the
  frontend needs: the BookieCap, the seeded demo Competition, the single demo
  Pool, and the PoolCap for that pool.
- **AC-012** — The frontend connects a Slush wallet, displays the single demo
  pool, and lets a participant register and place bets, and lets the PoolCap
  holder submit results, conclude, and claim — all against the testnet
  deployment, with transactions built via TS SDK 2.0 + dapp-kit-react.

## Architecture

**Language/runtime.** Move 2024 single package (`world_cup_pool`) split into
cohesive modules; Sui framework dependencies implicit (Sui ≥ 1.45). Frontend is
Next.js + React + TypeScript with `@mysten/dapp-kit` (React) and the TS SDK 2.0
transaction builder. Doc-grounding sources are cited per choice below.

**Seeded demo competition (the instance the frontend exposes).** FIFA 2026: 48
teams in 12 groups of 4. Phases/rounds: group stage → Round of 32 → R16 → QF →
SF → Final. The optional third-place playoff is OUT of the demo instance (the
contracts can express it, but the seeded data omits it to keep the bracket
single-final). Group results carry the admin-resolved ordered 32 qualified teams
(top 2 per group + 8 best third-placed) which seed R32; R32→Final auto-populate
from winners via bracket references. Default match weights: group=1, R32=2, R16=3,
QF=5, SF=8, Final=13.

**Object & ownership topology** (doc: `.sui-docs/develop/objects/object-ownership/`,
`.sui-docs/develop/objects/index.mdx`):

- **Competition — immutable (frozen) shared template.** Created by a BookieCap
  holder, then frozen via `transfer::freeze_object`. It is read-many / write-never
  after creation, which is exactly the immutable-object use case in the ownership
  decision matrix; freezing also guarantees pools cannot have their rules mutated
  out from under bettors. Pools reference it by ID. Knockout bracket references and
  point weights live here because they describe the competition, not any pool.
- **Pool — shared object.** Many distinct addresses register and bet
  concurrently, so the Pool must be multi-writer → shared (consensus). An
  address-owned or party object cannot serve an open participant set, so shared is
  the only fit per the decision matrix. Shared-object write contention is the known
  cost; we mitigate it by keeping each bet a small keyed insert into a child
  collection rather than a monolithic vector rewrite, so concurrent bets touch
  disjoint table entries.
- **PoolCap & BookieCap — address-owned capability objects** (doc:
  `.move-book-docs/book/programmability/capability.md`,
  `.move-book-docs/book/programmability/object-capability.md`). Owning the cap *is*
  the authority; admin functions take `&PoolCap` (or `&BookieCap`) and assert it
  matches the target Pool/Competition by a stored ID field. We prefer cap-ID
  assertion over (a) storing an admin `address` in the Pool — caps are
  transferable, so the organizer role can be handed over without a config write —
  and over (b) a witness — admin authority must be long-lived and storable, not a
  per-call drop-only proof. No address allowlists.
- **Participant records & bets — pool-owned dynamic collections, NOT per-user
  owned objects.** Bets and registrations are stored inside the Pool keyed by
  participant address and match id, using `Table` / dynamic fields (doc:
  `.sui-docs/develop/objects/dynamic-fields.mdx`,
  `.move-book-docs/book/programmability/dynamic-collections.md`). Rationale:
  scoring and standings must iterate/aggregate over all participants from inside
  the contract; per-user owned bet objects would scatter state and make on-chain
  scoring impossible without the caller supplying every object. `Table` gives
  unbounded keyed growth with O(1) access and avoids rewriting a giant vector on
  every bet (the contention mitigation above). A bounded registered-address
  `vector` is kept alongside for deterministic iteration during conclude/finalize.
- **Pot — `Balance<T>` inside the Pool, fee taken as `Coin<T>`** (doc:
  `.sui-docs/onchain-finance/`, Coin/Balance distinction in the ecosystem map).
  Entry fees arrive as `Coin<T>`, are joined into a single `Balance<T>` pot field;
  claims split a `Coin<T>` back out. `Balance<T>` is the storable, non-key value
  type appropriate for escrow held inside another object; `Coin<T>` is only used
  at the in/out boundary.

**Time gating** (doc: `.sui-docs/sui-stack/on-chain-primitives/access-time.mdx`):
betting functions take `&Clock` (the `0x6` shared singleton, immutable ref only —
`&mut Clock` fails to publish). Window close = earliest kickoff in the round −
60_000 ms, compared with `clock.timestamp_ms()`. Tests use
`clock::create_for_testing` / `increment_for_testing` to exercise the exact
boundary (one ms before vs at the cutoff).

**Round state machine.** Each round has a status: `Locked` (prerequisite not yet
resolved, teams not populated) → `Open` (prereq resolved + teams populated, bets
accepted subject to the clock gate) → `Resolved` (results submitted, write-once).
Round 1 transitions `Locked → Open` when the PoolCap holder activates the pool
(this also locks config). Submitting round N's results transitions N → `Resolved`
and N+1 → `Open`, populating N+1's team slots (group → admin-supplied ordered
seeding; knockout → bracket references from submitted winners). Submitting out of
order, or submitting twice for the same round, is rejected. A round with no
populated teams stays `Locked` and rejects bets.

**Module split** (doc: `.move-book-docs/book/move-basics/module.md`): `competition`
(template + bracket refs + weights + freeze), `pool` (registration, escrow, state
machine, conclude/claim), `betting` (bet placement + clock gate), `scoring`
(weight tabulation + tiered/tie-split allocation). Caps, version constants, and
shared error codes live in a small root `world_cup_pool` module. The split keeps
each concern testable in isolation while sharing the package's version constants.

**Events** (doc: ecosystem map — events & indexing): emit on pool creation,
registration, bet placed, results submitted, competition concluded, and prize
claimed, so the frontend can index pool state without bespoke RPC scraping.

**Payout: claim-based, not push-on-finalize.** Conclude computes and stores each
funded rank's share (or stores enough to compute it on claim); winners pull via a
claim function. Rationale: a push payout over an open participant set is unbounded
mass-transfer gas in one transaction and a shared-object contention hotspot;
claim-based spreads the writes, lets dust + unclaimed shares sit safely in the
pot, and is the explicit product decision.

**Upgradeability** (doc: `.sui-docs/develop/objects/versioning.mdx`,
`.sui-docs/develop/publish-upgrade-packages/`): standard upgradeable package,
UpgradeCap retained; Competition and Pool carry a `version: u64` field asserted on
entry so a future upgrade can migrate safely.

## Out of Scope

- Walrus / Seal integration (no blob storage, no encrypted/commit-reveal bets).
- On-chain FIFA tiebreak engine — group→knockout seeding is admin-submitted
  alongside the final group results; the chain does not compute standings from
  raw scores.
- Automated result oracle — results are admin-submitted by design.
- Result amendment / correction after a round is `Resolved` (write-once in v1).
- Third-place playoff in the seeded demo instance (contracts can express it).
- Multi-pool frontend, pool discovery/browse, or secondary markets — the UI
  exposes exactly one pre-created pool.
- Generic-`Coin<T>` selection in the UI — the shipped pool is SUI-only even though
  contracts stay generic.
- Refunds / pool cancellation flows, and partial-competition payouts.

## E2E Tests

> The browser e2e layer is the user-facing smoke + happy-path-plus-key-rejections
> layer over an already-deployed testnet pool (created in cycle C5). Exhaustive
> boundary and math coverage (exact kickoff-60s, write-once results, full weight
> schedule, tie-split, dust arithmetic, every negative path) lives in the Move
> unit tests (cycles C1-C3) and the localnet lifecycle (cycle C4); the e2e block
> below verifies the criteria a user can actually observe in the UI, including the
> rejections the UI must surface.
>
> **Coverage ownership (which test layer is authoritative per AC).** A criterion is
> fully covered when its authoritative layer passes; the e2e `covers:` fields below
> list only the user-facing subset each browser scenario evidences, not full proof.
>
> | AC | Authoritative layer | Browser e2e role |
> |----|---------------------|------------------|
> | AC-001, AC-002 | Move unit (C1) + localnet (C4) | not e2e-tested |
> | AC-003 | Move unit (C2) + localnet (C4) | not e2e-tested |
> | AC-004 | Move unit (C2) | E-002 happy + repeat-register |
> | AC-005 | Move unit (C2): unregistered/draw/out-of-window | E-003: 1X2 happy + double-bet + no-draw |
> | AC-006 | Move unit (C2): exact kickoff-60s boundary, locked round, round-1-activation, N>1-after-resolve | E-003: open-window bet + locked-not-bettable (smoke) |
> | AC-007 | Move unit (C3): out-of-order, malformed, ordered-seeding, write-once | E-004 wrong-cap + E-005 populate + re-submit-rejected |
> | AC-008 | Move unit (C3): full weight schedule + total=sum | E-005: scores update by weight |
> | AC-009 | Move unit (C3): multi-tier alloc, tie-split, dust + localnet (C4) | E-007: standings render + pot decreases by share |
> | AC-010 | Move unit (C3): all reject paths | E-006 pre-conclusion + E-007 double/non-winner claim |
> | AC-011 | testnet publish (C5) | not e2e-tested |
> | AC-012 | frontend cycles (C6-C8) + e2e (C9) | E-001..E-007 |

```yaml
- id: E-001
  name: Connect wallet and view the demo pool
  kind: ui
  preconditions: >
    Package published to testnet; demo Competition + Pool created; frontend
    configured with the recorded package ID and shared object IDs; dev Chrome on
    9222 with a funded Slush wallet.
  steps:
    - launch-dev-chrome and open the dapp
    - click Connect Wallet and approve the Slush connection popup via drive-slush-wallet
    - observe the single "Sui World Cup Office Pool" loads with entry fee, pot, and round status
  expected: >
    Wallet shows connected; the pool card renders the on-chain entry fee, current
    pot balance, and the active round's open/closed state read from the configured
    package/pool IDs.
  covers: [AC-012]
  tooling: chrome-devtools-mcp + drive-slush-wallet + launch-dev-chrome

- id: E-002
  name: Register as a participant
  kind: ui
  preconditions: Wallet connected; address not yet registered; entry fee affordable.
  steps:
    - read the displayed pot balance and participant count
    - click Register / Join Pool
    - approve the entry-fee payment transaction in the Slush popup
    - wait for confirmation
    - attempt to Register a second time from the same address
  expected: >
    The pot increases by exactly the entry fee and the participant count increments
    by one; the UI shows the address as registered; the repeat Register attempt is
    disabled or its transaction fails.
  covers: [AC-004]
  tooling: chrome-devtools-mcp + drive-slush-wallet

- id: E-003
  name: Place a bet and observe the rejection paths
  kind: ui
  preconditions: Registered participant; round 1 (group) window open (>60s before first kickoff).
  steps:
    - open the current round's match list
    - select a 1X2 outcome on a group match and submit the bet transaction
    - approve in Slush and wait for confirmation
    - attempt a second bet on the same match
    - inspect a knockout-round match (no draw option offered)
  expected: >
    The first bet is recorded and shown as the participant's selection; the second
    bet on the same match is rejected (UI prevents or transaction fails); knockout
    matches expose only winner choices (no draw), and a closed/locked round's
    matches are not bettable.
  covers: [AC-005, AC-006]
  tooling: chrome-devtools-mcp + drive-slush-wallet

- id: E-004
  name: Unauthorized admin action is rejected
  kind: ui
  preconditions: A wallet that does NOT hold the PoolCap is connected.
  steps:
    - attempt to reach the admin view / submit-results control as a non-PoolCap holder
    - if the control is reachable, attempt to submit results and approve in Slush
  expected: >
    The admin controls are hidden/disabled for the non-holder, or the submit-results
    transaction fails (wrong-cap rejected). No round transitions to Resolved.
  covers: [AC-007]
  tooling: chrome-devtools-mcp + drive-slush-wallet

- id: E-005
  name: Admin submits round results and the next round populates
  kind: ui
  preconditions: PoolCap holder wallet connected; group round's matches betting-closed.
  steps:
    - switch to the admin view as the PoolCap holder
    - enter the group match results plus the resolved next-round (R32) ordered seeding
    - submit and approve the results transaction
    - observe the next round and re-submission behavior
  expected: >
    The submitted round shows Resolved; the next round shows Open with its match
    slots populated deterministically from the ordered seeding / bracket refs;
    participant scores update by the matches' point weights for correct predictions;
    a re-submit of the now-Resolved round is rejected (write-once).
  covers: [AC-007, AC-008]
  tooling: chrome-devtools-mcp + drive-slush-wallet

- id: E-006
  name: Claim before conclusion is rejected
  kind: ui
  preconditions: Competition not yet concluded; participant registered.
  steps:
    - locate the Claim control before the admin concludes
    - if reachable, attempt to claim and approve in Slush
  expected: >
    Claim is disabled/unavailable before conclusion, or the claim transaction fails;
    no funds leave the pot.
  covers: [AC-010]
  tooling: chrome-devtools-mcp + drive-slush-wallet

- id: E-007
  name: Conclude, claim a prize, and reject the bad claims
  kind: ui
  preconditions: All rounds resolved so the competition can conclude; one wallet ranks in a funded tier, another does not.
  steps:
    - admin triggers conclude/finalize and approves the transaction
    - read the pot balance, then a winning participant clicks Claim and approves in Slush
    - attempt a second claim from the same winner
    - attempt a claim from a non-winning (unfunded-rank) participant
  expected: >
    Final standings render with per-participant points; the winner receives their
    tier share as Coin into their wallet and the pot decreases by exactly that
    amount; the second claim and the non-winner claim are both rejected; unclaimed
    shares and rounding dust remain in the pot and claimable.
  covers: [AC-009, AC-010]
  tooling: chrome-devtools-mcp + drive-slush-wallet
```

> E2E tests are owned by the final cycle's `tests.json` (Option D has no
> separate Phase F). The final cycle's `e2e_covers:` field lists which
> E ids it brings online.

## Cycle Plan

```yaml
- id: C1
  goal: >
    Move package scaffold + competition/pool data model. Create the
    world_cup_pool Move 2024 package (Move.toml, module split, version
    constants), the immutable Competition template (teams, phases/rounds,
    matches with kickoff + weight, knockout bracket references) created by a
    BookieCap holder and frozen, and the Pool over a Competition for a generic
    Coin<T> yielding a PoolCap bound by stored ID, with the Balance<T> pot
    field and Configuring state. NOTE: AC-011 here is scaffolding only
    (version fields on Competition/Pool + a package that builds and publishes);
    the actual testnet publish + ID export acceptance for AC-011 is owned by C5.
    Unit tests cover competition creation, freezing, pool creation, and
    capability identity assertion.
  files_affected:
    - Move.toml
    - sources/world_cup_pool.move
    - sources/competition.move
    - sources/pool.move
    - tests/competition_tests.move
    - tests/pool_tests.move
  acceptance: [AC-001, AC-002, AC-011]
  verification_cmd: sui move test
  goal_condition: |
    cycles/C1/result.json exists with status: pass AND
    cycles/C1/review.md has 0 critical clusters,
    or stop after 30 turns

- id: C2
  goal: >
    Betting + round state machine. Implement registration (pay exact entry
    fee into the Balance<T> pot, no double-register), the round state machine
    (Locked/Open/Resolved), entry-fee + bps-tier config settable only in
    Configuring and locked when round 1 is activated, and clock-gated bet
    placement (one bet per match, 1X2 for group / winner-only for knockout,
    window closes at first_kickoff-60s) using &Clock. Unit tests use
    clock::create_for_testing to hit the exact kickoff-60s boundary, plus
    double-register, double-bet, unregistered-bet, knockout-draw, bet-on-locked
    round, and post-lock config-change cases.
  files_affected:
    - sources/pool.move
    - sources/betting.move
    - tests/betting_tests.move
    - tests/pool_tests.move
  acceptance: [AC-003, AC-004, AC-005, AC-006]
  verification_cmd: sui move test
  goal_condition: |
    cycles/C2/result.json exists with status: pass AND
    cycles/C2/review.md has 0 critical clusters,
    or stop after 30 turns

- id: C3
  goal: >
    Scoring + result submission + prize distribution math. Implement PoolCap
    result submission (write-once per round; group results carry ordered
    next-round seeding; knockout rounds auto-populate slots from submitted
    winners via bracket references; out-of-order, wrong-cap, malformed, and
    re-submission rejected), weighted scoring per match, conclude + final
    standings ranking, N-tier bps allocation with equal tie-splits and dust
    retention, and claim-based payout (claim once, only by funded ranks, only
    after conclusion). Unit tests cover auto-population, scoring totals, tied
    standings tier-split, rounding dust retained-and-claimable, unclaimed
    shares, double-claim, and early-claim rejection.
  files_affected:
    - sources/scoring.move
    - sources/pool.move
    - tests/scoring_tests.move
    - tests/payout_tests.move
  acceptance: [AC-007, AC-008, AC-009, AC-010]
  verification_cmd: sui move test
  goal_condition: |
    cycles/C3/result.json exists with status: pass AND
    cycles/C3/review.md has 0 critical clusters,
    or stop after 30 turns

- id: C4
  goal: >
    Localnet integration: full competition lifecycle. Publish the package to a
    local node and PTB-drive an end-to-end lifecycle (create competition,
    create pool, configure fee + tiers, register multiple participants,
    activate round, place bets, submit results across rounds with
    auto-population, conclude, claim) via a scripted runner. The script asserts
    pot accounting, score totals, and claim amounts match expectations.
  files_affected:
    - scripts/localnet-lifecycle.sh
    - scripts/ptb/README.md
    - tests/integration_notes.md
  acceptance: [AC-001, AC-002, AC-003, AC-004, AC-005, AC-006, AC-007, AC-008, AC-009, AC-010]
  verification_cmd: bash scripts/localnet-lifecycle.sh
  goal_condition: |
    cycles/C4/result.json exists with status: pass AND
    cycles/C4/review.md has 0 critical clusters,
    or stop after 30 turns

- id: C5
  goal: >
    Testnet publish + config export. Publish the package to testnet retaining
    the UpgradeCap, create the demo FIFA 2026 Competition (48 teams, 12 groups,
    group->R32->R16->QF->SF->Final, no third-place) and the SUI demo Pool, and
    export the package ID, the Competition object ID, the Pool object ID, the
    BookieCap and PoolCap IDs, and note UpgradeCap custody, into a
    frontend-consumable config file (the authoritative AC-011 acceptance).
  files_affected:
    - scripts/testnet-publish.sh
    - scripts/seed-fifa2026.sh
    - frontend/src/config/deployment.json
  acceptance: [AC-011]
  verification_cmd: test -s frontend/src/config/deployment.json && jq -e '.packageId and .poolId' frontend/src/config/deployment.json
  goal_condition: |
    cycles/C5/result.json exists with status: pass AND
    cycles/C5/review.md has 0 critical clusters,
    or stop after 30 turns

- id: C6
  goal: >
    Frontend scaffold (Next.js + dapp-kit-react). Scaffold the pnpm
    TypeScript Next.js app with @mysten/dapp-kit providers (SuiClient on
    testnet, WalletProvider), wallet connect, and a pool view that reads the
    deployed pool's entry fee, pot, round status, participant count, and the
    viewer's registration/score state from chain using the exported deployment
    config and TS SDK 2.0.
  files_affected:
    - frontend/package.json
    - frontend/src/app/layout.tsx
    - frontend/src/app/page.tsx
    - frontend/src/providers.tsx
    - frontend/src/lib/sui.ts
  acceptance: [AC-012]
  verification_cmd: cd frontend && pnpm install && pnpm build
  goal_condition: |
    cycles/C6/result.json exists with status: pass AND
    cycles/C6/review.md has 0 critical clusters,
    or stop after 30 turns

- id: C7
  goal: >
    Frontend participant interaction. Build register and per-match bet flows:
    PTBs built with TS SDK 2.0 for paying the entry fee and placing 1X2 /
    winner-only bets, with disabled controls for closed windows and
    already-placed bets, and live pot/participant/round + per-participant score
    display.
  files_affected:
    - frontend/src/components/RegisterButton.tsx
    - frontend/src/components/MatchList.tsx
    - frontend/src/components/BetForm.tsx
    - frontend/src/lib/tx.ts
  acceptance: [AC-004, AC-005, AC-006, AC-012]
  verification_cmd: cd frontend && pnpm build
  goal_condition: |
    cycles/C7/result.json exists with status: pass AND
    cycles/C7/review.md has 0 critical clusters,
    or stop after 30 turns

- id: C8
  goal: >
    Frontend admin flows. Build the PoolCap-gated admin view: submit round
    results (group results with ordered next-round seeding; knockout winners),
    trigger conclude/finalize, a final-standings + claimable-share view, and a
    participant-facing claim button, all wired to TS SDK 2.0 PTBs and gated on
    holding the PoolCap.
  files_affected:
    - frontend/src/components/AdminPanel.tsx
    - frontend/src/components/ResultsForm.tsx
    - frontend/src/components/ClaimButton.tsx
    - frontend/src/lib/tx.ts
  acceptance: [AC-007, AC-009, AC-010, AC-012]
  verification_cmd: cd frontend && pnpm build
  goal_condition: |
    cycles/C8/result.json exists with status: pass AND
    cycles/C8/review.md has 0 critical clusters,
    or stop after 30 turns

- id: C9
  goal: >
    E2E automation. Drive the deployed dapp through the full lifecycle with
    chrome-devtools-mcp + drive-slush-wallet (launch-dev-chrome if 9222 is
    down): connect wallet, register, place bets, admin submit results so the
    next round populates, conclude, and claim a prize. Brings the E2E
    scenarios online and records the run.
  files_affected:
    - e2e/run-lifecycle.md
    - e2e/results.md
  acceptance: [AC-012, AC-004, AC-005, AC-006, AC-007, AC-008, AC-009, AC-010]
  e2e_covers: [E-001, E-002, E-003, E-004, E-005, E-006, E-007]
  verification_cmd: test -s e2e/results.md
  goal_condition: |
    cycles/C9/result.json exists with status: pass AND
    cycles/C9/review.md has 0 critical clusters AND
    e2e scenarios E-001..E-007 are exercised by this cycle,
    or stop after 30 turns
```

> Cycles run **sequentially**. The outer goal session reads this block,
> picks the next pending cycle, and spawns one `claude -p` child per cycle.

## /goal Conditions

Each cycle's authoritative `goal_condition` is the verbatim string in its Cycle
Plan entry above, mirrored into `.forge/state.json` at `cycles.<id>.goal_condition`
for the outer `/goal` orchestrator. The common shape is:

```
cycles/<id>/result.json exists with status: pass AND
cycles/<id>/review.md has 0 critical clusters,
or stop after 30 turns
```

C9 additionally requires the E2E scenarios E-001..E-007 to be exercised
(`e2e_covers`). A cycle is **done** when its `result.json` reports
`status: pass` with `review_clusters.critical == 0`; otherwise it is `fail`
and re-dispatched until the 30-turn cap.

## Reviewer Config

```yaml
model: opus
dimensions:
  - correctness
  - simplicity
  - security
  - sui-move-idioms
```

- The **length of `dimensions`** (4) = number of reviewers dispatched per cycle.
- `model: opus` is passed through to each reviewer's `Agent` dispatch.
- `sui-move-idioms` (Tier 3) is declared because the bulk of cycles C1–C5 are
  Sui Move; the reviewer enforces Move 2024 idioms, ownership choices, Clock
  usage, and capability discipline against the bundled docs.

## Reviewer Prompt

Review the cycle's diff against these dimensions, grounded in the bundled Sui
docs (`~/.claude/sui-pilot/.*-docs/` are authoritative over training memory):

- **correctness** — Does the code implement the cycle's acceptance criteria? Focus
  on the round state machine transitions, the exact kickoff−60s boundary
  (`<` vs `<=`), entry-fee escrow accounting (pot == fee × participants),
  one-bet-per-match enforcement, write-once result submission, deterministic
  knockout auto-population, weighted scoring totals, tier allocation summing to
  ≤ pot, equal tie-splits, dust retained-and-claimable, and claim-once /
  claim-only-when-concluded logic.
- **simplicity** — Flag accidental complexity, premature abstraction, and locked-in
  details (hardcoded paths, magic numbers) the criteria do not require. Prefer the
  lightest object/ownership and collection choice that works.
- **security** — Capability checks on every admin/claim path (assert cap matches
  target by ID; never trust a caller-supplied cap blindly), no unauthorized config
  changes after lock, no double-spend of escrow, no claim by non-winners, no
  rounding/reentrancy exploit that drains the pot, correct shared-object handling,
  and Clock taken as immutable ref only.
- **sui-move-idioms** — Move 2024 syntax (`module x::y;`, method-call syntax,
  `do!`/`fold!`/`destroy!`, named error constants, implicit framework deps),
  correct `Coin<T>` vs `Balance<T>` boundary use, appropriate dynamic-field/Table
  vs vector choice, OTW/witness/capability patterns, and version-field guarding.
  For frontend cycles, substitute TS SDK 2.0 migration correctness and dapp-kit
  React idioms.

Cluster findings by severity (critical/high/medium/low/info). A cycle passes only
with zero critical clusters.

## Agent Config hints

Routing hints live in `.forge/agent-config.md`. Summary: this is a `sui-dapp`
project. Move-source cycles (C1–C5) and the e2e/testnet cycles route to the
`sui-pilot` specialist (doc-first Move 2024 + TS SDK 2.0 authority); frontend
cycles (C6–C8) use the general implementer with `sui-pilot` consulted for any
`@mysten/*` SDK usage. The cycle child reads agent-config.md to pick the
`subagent_type` for source-touching dispatches.

---

## Notes for the outer goal session

Narrate each cycle's status in transcript so the Haiku evaluator can verdict the
aggregate goal: read `.forge/state.json`, pick the next pending cycle, spawn the
child, then read and quote `cycles/<id>/result.json` (`status`, `review_clusters`)
before advancing. Don't rely on the evaluator inferring state from filesystem
reads it can't see.

## Notes for cycle-child sessions

Each cycle child must surface, in transcript, the cluster summary it read from
`cycles/<id>/review.md` and the `result.json` it wrote (`status`, `summary`,
`winner_worker`, `review_clusters`). Move cycles must run `sui move test` green
before review; frontend cycles must `pnpm build` clean.
