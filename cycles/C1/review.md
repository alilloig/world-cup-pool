# Cycle C1 — consolidated review

## Executive summary

C1 (Move package scaffold + competition/pool data model) **passes**. All four
reviewers (correctness, simplicity, security, sui-move-idioms) reported zero
critical and zero high findings; I verified that verdict against the source and
confirm it holds — the OTW is sound, the PoolCap is correctly bound by stored ID
captured before the UID is consumed, the pot is an undrainable `Balance<T>`, and
the Competition is frozen with no mutable escape hatch. The suite is green (4/4,
re-run independently: `sui move test` → OK). The only actionable items are
low-severity hygiene/forward-scaffolding nudges (a doc ambiguity, a test-helper
duplication, dead sentinels, a missing version-assert helper, and `vector<u8>`
vs `String` for names) — none block the cycle.

## Cluster summary
- critical: 0
- high: 0
- medium: 0
- low: 5
- info: 7

## Critical findings

(none)

## High findings

(none)

## Medium findings

(none)

## Low / info findings

**C001 (low) — BracketRef.to_slot dual encoding (team-index vs positional)**
`sources/competition.move:45-52`. Dimension: correctness (R1-001). Evidence:
"Match.home_slot/away_slot are documented and used as indices into the teams
vector ... But BracketRef.to_slot is documented as '0 = home, 1 = away' — a
positional selector, a different encoding than the team-index meaning the slot
fields otherwise carry." Verified against source: `home_slot`/`away_slot` hold
team indices (or `NO_TEAM`), while `to_slot`'s doc comment is positional. The two
readings coincide only by accident; this is a latent foot-gun for the C3
auto-population logic that consumes these refs. No C1 code defect.
Recommendation: clarify the doc comment (or rename `to_slot` → `to_position`) to
state it is a positional selector distinct from the stored team-index values,
before C3 builds on it.

**C002 (low) — freeze_for_testing duplicates create_competition's body**
`sources/competition.move:114-122` / `195-210`. Dimension: simplicity (R2-001).
Evidence: "freeze_for_testing (lines 195-210) re-assembles and freezes a
Competition with the exact same field initialization as create_competition (lines
114-122)." Verified: both blocks construct `Competition { id, version, teams,
rounds, matches, bracket }` and freeze; they will drift if a field is added.
Recommendation: extract a private `fun build(...): Competition` both call, each
doing its own freeze. Single-sources the construction logic.

**C003 (low) — STATE_ACTIVE / STATE_CONCLUDED are dead code in C1**
`sources/pool.move:20-22` / `75-82`. Dimension: simplicity (R2-002). Evidence:
"STATE_ACTIVE / STATE_CONCLUDED constants and their public accessors
state_active() ... and state_concluded() ... are defined but never read or
asserted anywhere in C1." Verified: only `STATE_CONFIGURING` is exercised by
T-003; the other two states and their accessors are forward-scaffolding for the
C2 state machine and compile only because the public accessors reference them.
Recommendation: acceptable as deliberate scaffold; add a one-line "used by C2
state machine" comment mirroring the `EWrongCap` `#[allow(unused_const)]`
convention, or defer them to C2.

**C004 (low) — version stamped but never asserted; no version-guard helper**
`sources/pool.move:87` (and Competition equivalent at `competition.move:128`).
Dimension: security (R3-001). Evidence: "Pool and Competition each carry a
`version: u64` field stamped at creation ... but there is no
`assert_version`/`assert!(p.version == VERSION, ...)` helper anywhere." Verified:
the `version()` accessors only read the field; no assert exists, and the reserved
error constant `EWrongCap` is for cap-mismatch, not version. Not exploitable in
C1 (no state-mutating entry functions exist), but structural: if C2+ mutators
forget a version assert, a post-upgrade caller could drive an old-schema object
through new logic. Recommendation: add an `EWrongVersion` constant and an
`assert_version` helper now so later admin/claim paths are version-guarded by
default.

**C005 (low) — Team / Round names use vector<u8> instead of String**
`sources/competition.move:13` / `21`. Dimension: sui-move-idioms (R4-001).
Evidence: "Team.name and Round.name are typed vector<u8>. For human-readable,
UTF-8 display strings the idiomatic Sui 2024 type is std::string::String ...
which carries validation and is what dapp-kit / Display expect to render."
Verified: both `name` fields are `vector<u8>`. Works, but pushes encoding onto the
frontend and loses self-documentation. Worth deciding now because the Competition
layout is frozen (BCS layout locks in at C5 seeding). Recommendation: consider
`name: String` constructed via `string::utf8(bytes)` in `new_team`/`new_round`;
acceptable to defer if the frontend already decodes bytes.

- **C006 (info)** — Pool lifecycle modeled as a raw `u8` + sentinel accessors and
  no per-round status field. `sources/pool.move:18-22`. Dimensions: correctness
  (R1-003) + simplicity (R2-003), same concern merged. For a 3-state machine the
  `u8` is the lighter choice today; per-round Locked/Open/Resolved tracking is a
  C2 concern the current scaffold leaves room for. No defect.
- **C007 (info)** — `create_competition` performs no in-bounds validation of
  round/match/bracket/team indices. `sources/competition.move:106`. Dimension:
  correctness (R1-002). Acceptable for the C1 scaffold (AC-001 only requires the
  data be encoded and frozen), but because the object is frozen a malformed
  template is unrecoverable; add validation asserts before C3/C5 seeding.
- **C008 (info)** — `BookieCap` is intentionally a global authoring authority,
  NOT bound to a target; `_cap: &BookieCap` is a correct possession check.
  `sources/competition.move:106`. Dimension: security (R3-002). Flagged only so
  it is not mistaken for a missing check. Correct capability discipline.
- **C009 (info)** — Pot `Balance<T>` has no extracting/`&mut` accessor; only
  `pot_value` returning a copied `u64`. `sources/pool.move:107`. Dimension:
  security (R3-003). No drain path exists in C1. Keep deposit/claim
  internal/gated in C2/C3.
- **C010 (info)** — Object ownership topology is correct: Competition frozen, Pool
  shared, PoolCap returned-by-value not blind-transferred. `sources/pool.move:25-48`.
  Dimensions: security (R3-004) + sui-move-idioms (R4-004), merged. Matches the
  ownership decision matrix; abilities are correct (key-only shared Pool / frozen
  Competition, key+store caps, copy+drop+store plain data), `id: UID` first field.
- **C011 (info)** — `object::id(competition)` + `uid.to_inner()` mix is the
  standard Move 2024 idiom. `sources/pool.move:55`. Dimension: sui-move-idioms
  (R4-002). No action.
- **C012 (info)** — OTW-gated singleton `init` is correct and idiomatic:
  `WORLD_CUP_POOL` is drop-only / no fields / non-generic / module-name uppercase
  and consumed by-value in `init` (`world_cup_pool.move:22` struct, `:31` init),
  minting one `BookieCap` to the publisher. Dimensions: sui-move-idioms (R4-003) +
  security (OTW notes in R3 summary), merged. Prevents a future upgrade re-running
  init to re-mint the cap.

## Test & coverage notes

No test-vs-impl or coverage finding rose to medium+. All four C1 tests
(T-001..T-004) assert real values — team names, slot indices, the bracket tuple,
the cap-id cross-check at creation and post-share, zero pot, and version — not
trivial truisms (verified by reading `tests/competition_tests.move` and
`tests/pool_tests.move`). The suite was re-run independently for this review:
`sui move test` → Total tests: 4; passed: 4; failed: 0. The
`#[test_only] freeze_for_testing` bypass of the BookieCap gate cannot reach the
production surface (R3-004); the C002 duplication it introduces is the only
test-helper concern and is low-severity.

## Build / dependency / ops notes

No dep/build/ops finding rose to medium+. `Move.toml` is edition 2024 with
implicit framework dependencies (no explicit `Sui = {...}`), confirmed idiomatic
by sui-move-idioms (R4-004). Package builds clean. AC-011 here is scaffold-only
(version fields present on both `Competition` and `Pool`, package builds); the
authoritative testnet publish + ID export is owned by C5 per the cycle plan. No
action items.

## Methodology

- 4 reviewers dispatched, matching `## Reviewer Config` dimensions:
  correctness (R1), simplicity (R2), security (R3), sui-move-idioms (R4). No
  reviewer dropout; all four `subagent-*.json` files parsed cleanly as arrays.
- Coverage: 3 source files (`competition.move`, `pool.move`, `world_cup_pool.move`)
  × 4 reviewers, 15 raw findings total (R1:3, R2:4, R3:4, R4:4).
- Clusters before split: 12; after split: 12 (no mega-cluster required splitting —
  the largest co-located cluster, `competition.move:106`, holds two distinct
  concerns from two dimensions and was kept as separate clusters C007/C008 rather
  than collapsed). Two info clusters were merged across dimensions where they
  flagged the same concern (C006: state representation, R1-003+R2-003; C010:
  ownership topology, R3-004+R4-004).
- Verification: all four reviewers reported 0 critical / 0 high, so no cluster
  matched the critical/high severity trigger. I nonetheless verified the
  load-bearing security/correctness claims against source (OTW soundness; PoolCap
  ID captured before UID consumption; undrainable `Balance<T>` pot; frozen
  Competition with no escape hatch; tests assert real values). All held — 0 false
  positives caught, 0 clusters downgraded, 0 rejected. The 0-critical / 0-high
  verdict is confirmed against the actual code, not trusted blindly.

<!-- cluster-summary
critical: 0
high: 0
medium: 0
low: 5
info: 7
total_clusters: 12
verdict: pass
-->
