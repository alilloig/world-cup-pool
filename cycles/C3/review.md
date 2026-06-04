# Code Forge — Cycle C3 Consolidated Review

- **Cycle:** C3
- **Package:** world_cup_pool (`sui-world-cup-pool`)
- **Scope:** Result submission, scoring/ranking, payout allocation + claim (`sources/pool.move`, `sources/scoring.move`)
- **Date (UTC):** 2026-06-04T11:20:00Z
- **Reviewers:** subagent-1 (correctness), subagent-2 (security), subagent-3 (simplicity), subagent-4 (sui-move-idioms)
- **Verdict:** **PASS** — 0 critical clusters, 0 high clusters, source-verified post-remediation

## Machine-readable cluster summary

```
CLUSTER_SUMMARY: {"cycle":"C3","critical_clusters":0,"high_clusters":0,"medium_clusters":0,"low_clusters":5,"info_clusters":3,"open_clusters":8,"resolved_clusters":6,"verdict":"pass"}
```

All critical/high/medium findings were remediated before this consolidation and are confirmed fixed
against the **current** source (see "Remediation verified"). The cluster summary above counts each
cluster at its **current** severity/status: the six remediated clusters are `resolved`; the eight
deferred clusters carry their open severity (5 low + 3 info). There are 0 open critical and 0 open
high clusters.

## Cluster table

| id | dimension(s) | severity | file:line | status | description |
|----|--------------|----------|-----------|--------|-------------|
| CL-01 | security | resolved (was CRITICAL) | pool.move:235-237 | resolved | Empty/all-zero distribution would lock the entire entry-fee escrow forever (no refund path). `activate()` now asserts `!distribution.is_empty()` + `dist_sum > 0` (`ENoDistribution`). (security-1) |
| CL-02 | security + correctness | resolved (was HIGH) | pool.move:435-439 | resolved | `submit_group_results` wrote unvalidated seeding into write-once knockout slots. Now asserts `seeding.length() == 2 * next_matches.length()` and per-seed `< team_count` or `== no_team()` (`EBadResults`). Merges security-2 + correctness-3. |
| CL-03 | correctness | resolved (was MEDIUM) | pool.move:295-303 | resolved | Knockout submission accepted DRAW(1) and silently advanced the AWAY team. `assert_valid_winners(..., knockout=true)` now permits only HOME/AWAY (`EBadResults`). (correctness-1) |
| CL-04 | security | resolved (was MEDIUM) | pool.move:415,468 | resolved | No round-kind guard let group/knockout submitters run on the wrong round type, permanently bricking bracket population. Both submitters now assert `round_is_knockout` matches (`EWrongRoundKind`). (security-3) |
| CL-05 | correctness + security | resolved (was LOW) | pool.move:590 | resolved | `claim()` by an unregistered address aborted with a raw table-borrow code, not the contract's typed reject. Now asserts `payouts.contains(who)` first → `ENothingToClaim`. Merges correctness-2 + security-4. |
| CL-06 | idioms + simplicity | resolved (was MEDIUM/LOW) | pool.move:489 | resolved | `populated_slot` aborted with magic code `0`. Now uses named `ESlotNotPopulated` constant, restoring the module's named-error idiom. Merges idioms-1 + simplicity-5. |
| CL-07 | simplicity + idioms | low | pool.move:492-505 / scoring.move:48-60 | open | Descending insertion sort duplicated verbatim between `scoring::allocate` and `pool::conclude`; rank and share ordering must be kept in lockstep. Merges simplicity-1 + idioms-2. |
| CL-08 | simplicity | low | pool.move:35-36 | open | `SELECTION_HOME`/`SELECTION_AWAY` re-declared in pool, mirroring betting's source of truth; can drift. (simplicity-2) |
| CL-09 | simplicity | low | pool.move:507-514 | open | Exploratory thinking-out-loud comment block left in `conclude()`; narrates uncertainty + test ids instead of the final rule. (simplicity-3) |
| CL-10 | simplicity | low | pool.move:405-420 | open | Inline seeding loop hard-unrolls two-slots-per-match writes; asymmetric with the knockout path's `auto_populate_from_bracket` delegation. (simplicity-4) |
| CL-11 | idioms | low | pool.move:266-272,277 | open | A few manual index `while`-loops (e.g. `matches_for_round`) where `do!`/`do_ref!` macros (already used in-module) read cleaner/safer. (idioms-3) |
| CL-12 | correctness | info | scoring.move:100 | open | Over-provisioned distribution tiers beyond participant count leave their bps unallocated and retained in the pot (retain-don't-redistribute). Intended; confirm/document semantics. (correctness-4) |
| CL-13 | correctness | info | pool.move:347 | open | `auto_populate_from_bracket` fills only bracket-referenced slots; chained-knockout away slots stay `no_team()`. Correct given bracket data; no fund/scoring impact. (correctness-5) |
| CL-14 | security + simplicity + idioms | info | pool.move:240,389,481,559 | open | Positive confirmations (no action): reentrancy-safe claim ordering (security-5), version+cap guards on all C3 entry points (security-6), intentional `ParticipantRecord` state materialisation (simplicity-6), acceptable phantom-`T` helpers (idioms-4), idiomatic Coin/Balance boundary (idioms-5). |

Open clusters: **8** (5 low + 3 info). Resolved clusters: **6** (all prior critical/high/medium). Open critical/high clusters: **0**.

## Critical findings

(none open) — CL-01 resolved. See "Remediation verified" item 1.

## High findings

(none open) — CL-02 resolved. See "Remediation verified" item 2.

## Medium findings

(none open) — CL-03, CL-04, CL-06 resolved. See "Remediation verified" items 3, 4, 6.

## Low / info findings

- **CL-07 (low):** Extract one `scoring::sorted_indices_desc(points)` (or return `(shares, ranks)` from `allocate`) and call from both sites.
- **CL-08 (low):** Promote selection constants/accessors to a single owner module; have pool + betting read from there.
- **CL-09 (low):** Replace the exploratory block with a one-line statement of the actual tie-rank rule.
- **CL-10 (low):** Extract `populate_slots_from_seeding(...)` mirroring `auto_populate_from_bracket`.
- **CL-11 (low):** Convert simple read/validate loops to `do!`/`do_ref!`; leave sorts and break-bearing searches as explicit loops.
- **CL-12 (info):** Document retain-don't-redistribute, or add an explicit renormalisation step if reflow is desired.
- **CL-13 (info):** v1-acceptable; frontend must supply complete bracket refs if fully-resolved matchups are needed.
- **CL-14 (info):** No action — positive confirmations recorded for the forensic trail.

## Remediation verified

Each prior critical/high/medium fix was re-read against the **current** source:

1. **CL-01 — empty-distribution pot lock (was CRITICAL):** `pool.move:235-237` — `activate()` asserts `!pool.distribution.is_empty()` then computes `dist_sum = distribution.fold!(0, |acc, s| acc + s)` and asserts `dist_sum > 0`, both `ENoDistribution`, before `state = STATE_ACTIVE`. **Adversary path closed:** the operator foot-gun (activate with the default `vector[]` distribution → `allocate` returns all-zero shares → every `claim` aborts `ENothingToClaim` → entire escrow stranded with no refund path) is now unreachable: the pool cannot leave `Configuring` without a non-empty, positive-sum distribution. Verified resolved.
2. **CL-02 — unvalidated seeding (was HIGH):** `pool.move:435-439` — before writing any slot, `submit_group_results` asserts `seeding.length() == 2 * next_matches.length()` (`EBadResults`) and per-seed `*seed < team_count || *seed == competition::no_team()` (`EBadResults`). The write loop (442-448) runs only after validation. Wrong-length/out-of-bounds fat-fingers are now rejected rather than permanently corrupting the write-once bracket. Verified resolved.
3. **CL-03 — DRAW on knockout (was MEDIUM):** `pool.move:295-303` — `assert_valid_winners(winners, expected_count, knockout)` rejects anything but `SELECTION_HOME`/`SELECTION_AWAY` when `knockout == true`; `submit_knockout_results` calls it with `true` (`pool.move:474`), `submit_group_results` with `false` (`pool.move:422`). A DRAW on a knockout round now aborts `EBadResults` instead of silently advancing the AWAY team. Verified resolved.
4. **CL-04 — round-kind guard (was MEDIUM):** `pool.move:415` — `submit_group_results` asserts `!competition.round_is_knockout(round_idx)` (`EWrongRoundKind`); `pool.move:468` — `submit_knockout_results` asserts `competition.round_is_knockout(round_idx)` (`EWrongRoundKind`). Applying a submitter to the wrong round type is rejected before any state mutation. Verified resolved.
5. **CL-05 — unregistered claim (was LOW):** `pool.move:590` — `claim()` asserts `pool.payouts.contains(who)` (`ENothingToClaim`) before `borrow_mut` (591); `claimable > 0` is also `ENothingToClaim` (593). Every ineligible claimer now receives the documented typed abort. Verified resolved.
6. **CL-06 — magic abort code (was MEDIUM/LOW):** `pool.move:66` defines `const ESlotNotPopulated: u64 = 16;` and `pool.move:489` uses `assert!(team != competition::no_team(), ESlotNotPopulated)`. No bare `0` abort remains in the module. Verified resolved.

## Build / test gate results

- `sui move build` — warning-free: `INCLUDING DEPENDENCY MoveStdlib` / `INCLUDING DEPENDENCY Sui` / `BUILDING world_cup_pool` (0 warnings).
- `sui move test` — `Test result: OK. Total tests: 54; passed: 54; failed: 0` (54/54), including the new C3 regression tests (`submit_results_invalid_winner_rejected`, `submit_results_wrong_cap_rejected`, `submit_results_wrong_match_count_rejected`, `unpopulated_slot_read_rejected`, and others).
- LSP / `move_diagnostics` — reported clean by reviewers on both source files.

## Backlog (deferred to C4+)

Non-blocking, carry forward:

- **CL-07 (low):** Single-source the descending sort — `scoring::sorted_indices_desc` reused by `allocate` and `conclude`, or have `allocate` return `(shares, ranks)` from one sort so standings and pot split are provably co-derived.
- **CL-08 (low):** Move `SELECTION_HOME`/`SELECTION_AWAY` to one owner module (root `world_cup_pool` shared constants or betting accessors) and have pool read from there.
- **CL-09 (low):** Replace the 11-line exploratory comment in `conclude()` (pool.move:507-514) with a single statement of the settled tie-rank rule.
- **CL-10 (low):** Extract `populate_slots_from_seeding(...)` so the group path matches the knockout path's abstraction level.
- **CL-11 (low):** Convert the simple validation/read `while`-loops to `do!`/`do_ref!`; leave insertion sorts and the early-`break` bracket search explicit.
- **CL-12 (info):** Document the retain-don't-redistribute payout semantics (over-provisioned tiers keep their bps in the pot), or add explicit renormalisation if reflow is intended.
- **CL-13 (info):** Accept partial bracket away-slot population for v1; require complete home+away bracket refs in the Competition template if the frontend needs fully-resolved matchups.
- **CL-14 (info):** No action — positive confirmations (reentrancy-safe ordering, auth/version guards, intentional state materialisation, phantom-T helpers, Coin/Balance boundary).

## Conclusion

**C3 passes with 0 critical clusters and 0 high clusters.** All six remediated findings — the
critical empty-distribution pot lock (CL-01), the high unvalidated-seeding corruption (CL-02), the
DRAW-on-knockout advancement (CL-03), the missing round-kind guard (CL-04), the untyped
unregistered-claim abort (CL-05), and the magic-`0` abort code (CL-06) — are confirmed fixed against
the current `sources/pool.move`, not merely asserted, with concrete cited lines and (for the
critical) a closed adversary path. The result-submission, weighted-scoring/dense-rank, pot
allocation (`sum(shares) <= pot`), and reentrancy-safe claim flows are sound; auth (PoolCap-by-ID)
and version guards are present on every new C3 entry point. The package builds warning-free, 54/54
tests pass (including new negative regressions), and the LSP is clean. The eight remaining open
clusters are all low/info (a duplicated sort, mirrored selection constants, an exploratory comment,
an asymmetric seeding loop, a few manual loops, and three info notes) and are deferred to C4+ as
non-blocking backlog.

## Methodology

- 4 reviewers dispatched (dimensions: correctness, security, simplicity, sui-move-idioms). No
  dropped dimensions; all four `subagent-*.json` parsed cleanly as finding arrays.
- Coverage: 2 source files (`pool.move`, `scoring.move`) × 4 lenses; 25 raw findings across reviewers.
- Clusters before split: 14; after split: 14 (no mega-cluster required splitting — overlapping
  duplicate findings were merged into CL-02, CL-05, CL-06, CL-07, CL-14).
- Verification: 6 critical/high/disputed/resolved clusters verified against current source
  (CL-01..CL-06), plus build/test gates re-run live (0 warnings, 54/54). 0 false positives caught;
  all critical/high/medium findings were legitimate and are confirmed remediated.
