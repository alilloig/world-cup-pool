# Localnet Integration Notes — Cycle C4

## Purpose

C4 is the localnet publish + PTB lifecycle cycle. Unlike the Move-unit cycles
(C1–C3), there are no `#[test]` functions here. The "tests" are lifecycle
**assertions** driven by `scripts/localnet-lifecycle.sh`, which publishes the
package to a running localnet and walks the full pool lifecycle end-to-end:
publish → create_pool → configure → register → activate → bet → submit results →
score → allocate → conclude → claim — asserting the expected on-chain state at
each step.

Verification command:

```
bash scripts/localnet-lifecycle.sh
```

RED state: the runner does not yet exist (or fails). The GREEN step implements
`scripts/localnet-lifecycle.sh` so that every assertion below passes against a
live localnet.

## AC → Assertion mapping

| Assertion | AC | What it asserts |
|-----------|------|-----------------|
| T-C4-01 | AC-001 | Package publishes; Competition object created and immutable (frozen), with expected teams/rounds/matches counts. |
| T-C4-02 | AC-002 | `pool::create_pool<SUI>` creates a shared Pool and returns a PoolCap to the admin address. |
| T-C4-03 | AC-003 | `set_entry_fee` + `set_distribution` configure the pool before activation; config is locked after `activate` (post-activation change rejected). |
| T-C4-04 | AC-004 | Register N participants each paying `entry_fee` Coin<SUI>; `pot_value == N * entry_fee` and `participant_count == N`. |
| T-C4-05 | AC-005 | `activate<SUI>(pool, cap, &Clock)` opens betting; round status transitions to the open/active state. |
| T-C4-06 | AC-006 | `place_bet<SUI>` within the kickoff−60s window succeeds; a bet after lock is rejected. |
| T-C4-07 | AC-007 | `submit_group_results` auto-populates the knockout bracket; subsequent rounds become submittable. |
| T-C4-08 | AC-008 | Weighted scoring — `score_of(participant)` equals the expected score from correct predictions. |
| T-C4-09 | AC-009 | Tier allocation never exceeds the pot; sum of `claimable_share` ≤ `pot_value`; ties split and dust handled. |
| T-C4-10 | AC-010 | `conclude<SUI>` then `claim<SUI>` returns a Coin<SUI> equal to `claimable_share`; second claim by same participant rejected; total claimed ≤ `pot_value`. |

## Run log

_To be filled by the GREEN step (publish digest, object IDs, per-assertion
pass/fail, and the final runner exit status)._
