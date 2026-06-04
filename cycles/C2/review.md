# Code Forge — Cycle C2 Consolidated Review

- **Cycle:** C2
- **Package:** world_cup_pool (`sui-world-cup-pool`)
- **Scope:** Betting + per-round state machine (`sources/pool.move`, `sources/betting.move`)
- **Date (UTC):** 2026-06-04T08:40:48Z
- **Reviewers:** subagent-1 (correctness), subagent-2 (simplicity), subagent-3 (security), subagent-4 (sui-move-idioms)
- **Verdict:** **PASS** — 0 critical clusters, 0 high clusters, source-verified post-remediation

## Machine-readable cluster summary

```
CLUSTER_SUMMARY: {"cycle":"C2","critical_clusters":0,"high_clusters":0,"medium_clusters":0,"low_clusters":3,"info_clusters":4,"open_clusters":7,"resolved_clusters":4,"verdict":"pass"}
```

## Cluster table

| id | severity | dimension(s) | file:line | title | status | detail |
|----|----------|--------------|-----------|-------|--------|--------|
| CL-01 | resolved (was CRITICAL) | security + idioms | pool.move:324 | `record_bet` visibility | resolved | Now `public(package)`; sole caller is intra-package `betting::place_bet` (betting.move:114). External forging impossible. Merges SEC-C2-01 + IDIOM-001. |
| CL-02 | resolved (was HIGH) | security | betting.move:90 | Foreign-competition substitution | resolved | `place_bet` asserts `object::id(competition) == pool.competition_id()` as step 0 (EWrongCompetition), ahead of every competition-derived rule. SEC-C2-02. |
| CL-03 | resolved (was MEDIUM) | correctness + security | betting.move:112 | Window-close underflow | resolved | Additive form `now + 60_000 < first_kickoff`; no subtraction/underflow path. Boundary exact (tested). Merges SEC-C2-03 + C2-RE-COR-1 fix basis. |
| CL-04 | resolved (was MEDIUM) | idioms + security | pool.move:253-255,266,278,296,308,325 | Missing version guard | resolved | `assert_version` helper called first in all 5 `&mut Pool` mutators (set_entry_fee, set_distribution, activate, register, record_bet). Matches canonical move-book upgrade idiom. Merges IDIOM-002 + SEC-C2-04. |
| CL-05 | low | simplicity | pool.move:82-84,90,315 | `participant_count` duplicates `Table::length()` | open | Counter is derivable from `participants.length()`; maintained by hand → drift risk. Non-blocking; pot invariant currently holds. (SIMP-C2-001) |
| CL-06 | low | simplicity | pool.move:295 | `activate` takes unused `&Clock` | open | `_clock` bound and never read; threads 0x6 through callers/tests for no behaviour. Window gate lives in `place_bet`. (SIMP-C2-002) |
| CL-07 | low | idioms | betting.move:118-132 | `earliest_kickoff_in_round` hand-written while-loop | open | Stylistic; not a foldable in-scope vector (data behind Competition accessors). Correct as written. (IDIOM-004) |
| CL-08 | info | simplicity | pool.move:135-148,189-197,330 | Dead C3-forward sentinels/accessors | open | `state_active`, `state_concluded`, `round_resolved`, public `current_round` unexercised in C2 (C3 conclude/result concerns). (SIMP-C2-004) |
| CL-09 | info | simplicity | betting.move:40,66-68 | `EInvalidSelection` guard + `window_close_lead_ms` accessor unexercised | open | No negative test for out-of-range selection; accessor has no call site (frontend-forward). Defensive/forward surface, not a defect. (SIMP-C2-005) |
| CL-10 | info | simplicity | pool.move:88 | `participants` is `Table<address,bool>` used as a set | open | `bool` payload always `true`; set-semantics modelling smell. No correctness impact. (SIMP-C2-006) |
| CL-11 | info | correctness | betting.move:118-120 | Empty-round → `u64::MAX` latent assumption + additive overflow note | open | Both unreachable in current flow (`round_idx` always derived from an existing match; on-chain clock ≪ u64::MAX). Latent notes only. Merges C2-RE-COR-1 + C2-RE-COR-2. |

Open clusters: **7** (3 low + 4 info). Resolved clusters: **4** (all prior critical/high/medium). Open critical/high clusters: **0**.

## Remediation verified

Each prior critical/high/medium fix was re-checked against the **current** source:

1. **`record_bet` → `public(package)`** — `pool.move:324`: `public(package) fun record_bet<T>(...)`. Grep confirms sole caller is `betting::place_bet` at `betting.move:114`. (CL-01)
2. **`place_bet` competition binding (`EWrongCompetition`)** — `betting.move:90`: `assert!(object::id(competition) == pool.competition_id(), EWrongCompetition);` placed before all competition-derived rules. (CL-02)
3. **register config-freeze (`ERegistrationStarted`)** — `pool.move:270` (set_entry_fee) and `pool.move:281` (set_distribution): `assert!(pool.participant_count == 0, ERegistrationStarted);`. Freezes config once any registration occurs, preserving `pot == entry_fee * participant_count`. (part of AC-004; supports CL-05 invariant)
4. **Window underflow → additive form** — `betting.move:112`: `assert!(clock.timestamp_ms() + WINDOW_CLOSE_LEAD_MS < first_kickoff, EWindowClosed);`. No subtraction anywhere. (CL-03)
5. **Version guard on all 5 mutators** — `pool.move:253-255` defines `assert_version`; called as first statement in `set_entry_fee` (266), `set_distribution` (278), `activate` (296), `register` (308), `record_bet` (325). (CL-04)

Stale finding note: **SIMP-C2-003** (duplicate `has_bet`/`bet_selection` in `betting.move`) — subagent-2 reviewed pre-remediation. Verified against current `sources/betting.move`: the module ends at line 132 with no `has_bet`/`bet_selection` functions; the accessors exist only in `pool.move:335,340`. **Marked resolved / not carried into the cluster table.**

Build/test gates:
- `sui move build` — warning-free (`BUILDING world_cup_pool`, no warnings).
- `sui move test` — `Test result: OK. Total tests: 25; passed: 25; failed: 0`.
- `move_diagnostics` reported clean by reviewers on both files (LSP-clean).

## Backlog (deferred to C3+)

Non-blocking, carry forward:

- **CL-05 (low):** Drop `participant_count`; derive from `participants.length()` to eliminate hand-maintained drift.
- **CL-06 (low):** Remove the unused `&Clock` param from `activate` (re-add only if activation-time timestamping is genuinely needed).
- **CL-07 (low):** If a `competition.matches_in_round(...)` accessor is added later, refactor `earliest_kickoff_in_round` to a `fold!`.
- **CL-08 (info):** `state_active` / `state_concluded` / `round_resolved` / public `current_round` are exercised once C3 lands conclude/result-submission; acceptable to keep as documenting constants.
- **CL-09 (info):** Add an `#[expected_failure(abort_code = ...EInvalidSelection)]` test, or accept the guard as intentional defensive validation; revisit `window_close_lead_ms` when the frontend consumes it.
- **CL-10 (info):** Optionally model `participants` with a unit/empty value to signal set semantics, or replace count+Table with the spec's registered-address vector if C3 needs ordered iteration.
- **CL-11 (info):** Optionally assert `earliest != u64::max_value!()` defensively in `earliest_kickoff_in_round`, or document the populated-round precondition; the additive-overflow path is unreachable.

## Conclusion

**C2 passes with 0 critical clusters.** All four prior critical/high/medium findings (unguarded `record_bet`, foreign-competition substitution, window underflow, missing version guards) are confirmed fixed against the current source, not merely asserted. The betting flow and per-round state machine (`Configuring → Active`; round `Locked / Open / Resolved` derived from `state + current_round`) are implemented with sound validation ordering, exact-fee escrow, one-bet-per-(participant, match) keying, and 1X2-vs-knockout selection rules. The 25/25 test suite is green, the package builds warning-free, and the LSP is clean. Remaining open items are all low/info (derived-state redundancy, an unused `&Clock`, a stylistic loop, and forward-looking C3 surface) and are deferred to C3+ as non-blocking backlog.
