# Localnet Integration Notes — Cycle C4

## Purpose

C4 is the localnet publish + PTB lifecycle cycle. Unlike the Move-unit cycles
(C1–C3), there are no `#[test]` functions here. The "tests" are lifecycle
**assertions** driven by [`scripts/localnet-lifecycle.sh`](../scripts/localnet-lifecycle.sh),
which publishes the package to a running localnet and walks the full pool
lifecycle end-to-end: publish → create_competition (frozen) → create_pool →
configure → register → activate → bet → submit results → score → allocate →
conclude → claim — asserting the expected on-chain state at each step.

Everything is driven through the existing **public** Move API via `sui client
ptb` programmable transaction blocks; no Move source was changed. See
[`scripts/ptb/README.md`](../scripts/ptb/README.md) for prerequisites and how
the package ID is captured.

Verification command:

```
bash scripts/localnet-lifecycle.sh
```

The runner exits `0` only if every assertion passes, printing
`PASS — all N/N assertions passed`. It is idempotent: each run does a fresh
`test-publish` into a throwaway pubfile (new package id) and generates a fresh
second participant address, never relying on prior state.

## AC → Assertion mapping

| Assertion | AC | What it asserts (shell assertions) |
|-----------|------|-----------------|
| T-C4-01 | AC-001 | Package publishes; `Competition` created and **Immutable** (frozen) via the public `create_competition` path, with `team_count==2`, `round_count==2`, `match_count==2`, `version==1`. |
| T-C4-02 | AC-002 | `pool::create_pool<SUI>` creates a **Shared** Pool and returns a `PoolCap` **address-owned by the admin**. |
| T-C4-03 | AC-003 | `set_entry_fee` + `set_distribution` configure the pool before activation (`entry_fee`, `distribution` read back); a `set_entry_fee` **after** `activate` aborts with **`ENotConfiguring` (code 2)**. |
| T-C4-04 | AC-004 | Two participants each `register<SUI>` paying exactly `entry_fee` (coin split from gas); `pot_value == 2·entry_fee` and `participant_count == 2`. |
| T-C4-05 | AC-005 | `activate<SUI>(pool, cap, 0x6)` → `state == ACTIVE(1)`; round 0 status → `OPEN(1)`. |
| T-C4-06 | AC-006 | `place_bet<SUI>` within the kickoff−60s window succeeds (two bets recorded; Alice's selection == HOME); a bet on a **past-kickoff** pool is rejected with **`EWindowClosed` (code 104)**. |
| T-C4-07 | AC-007 | `submit_group_results` (winners + seeding) auto-populates the Final's slots to `[T0,T1]`; round 1 transitions to `OPEN(1)`. |
| T-C4-08 | AC-008 | Weighted scoring — `score_of(Alice) == 14` (group 1 + final 13), `score_of(Bob) == 0`. |
| T-C4-09 | AC-009 | `conclude<SUI>` → `state == CONCLUDED(2)`; `rank_of(Alice)==1`, `rank_of(Bob)==2`; `sum(claimable_share) ≤ pot_value`; Alice's share == full pot, Bob's == 0. |
| T-C4-10 | AC-010 | `claim<SUI>` returns a Coin whose value == `claimable_share`; `pot` drops by exactly that; `has_claimed(Alice)==true`; total claimed ≤ pot; a second claim aborts with **`EAlreadyClaimed` (code 14)**. |
| T-C4-11 | AC-003 | **Unauthorized-cap rejection**: calling `set_entry_fee` on the main pool with a *different* pool's `PoolCap` (POOL2's `CAP2`) aborts with **`EWrongCap` (code 1)** — `assert_configuring` checks `cap.pool_id == object::id(pool)` before any state check, so the wrong-cap path fires regardless of pool state. |

Tie-splitting and integer-division dust (remaining facets of AC-009) are
exhaustively covered by the Move unit tests `payout_tests::T-037`/`T-038` and
`scoring_tests`; the integration run asserts the on-chain **invariant**
`sum(claimable_share) ≤ pot_value` that those facets must never violate.

### Negative tests assert the *exact* abort code

Every negative path asserts the specific Move abort code, not just "it failed":
the `ptb_aborts <code> …` helper requires the failed tx to carry the
`aborted within function … with code N` signature **and** that `N` equals the
expected code. The sui 1.69.2 CLI emits a Move abort as a human-readable line
(it ignores `--json` for aborts), so the helper parses the integer after
`with code`. Codes are verified against the Move sources:
`betting.move` (`EWindowClosed = 104`) and `pool.move`
(`ENotConfiguring = 2`, `EWrongCap = 1`, `EAlreadyClaimed = 14`). This prevents
a vacuous pass where any failure (a build/RPC error, or an abort with the wrong
code) would otherwise be accepted.

### Deferred coverage: `BracketRef` auto-population

The runner seeds the Final's slots via `submit_group_results`' explicit
`seeding` arg and passes an **empty** `vector<BracketRef>` to
`create_competition` (mirroring the `payout_tests::T-039` fixture). The
alternative slot-population path — `new_bracket_ref(from_match, to_match,
to_slot)` driving bracket-based auto-population — is **not** exercised here.
This is a **known, deferred coverage gap** inherited from the T-039 fixture, not
a regression; full bracket auto-population is left to a future cycle (the unit
suite covers the `BracketRef` mechanics directly).

### Scenario (mirrors `payout_tests::T-039`)

Teams `T0`, `T1`. Round 0 `Group` (match 0: `T0` vs `T1`, weight 1). Round 1
`Final` (knockout, match 1, weight 13). Group seeding `[T0, T1]` feeds the
Final. Entry fee `0.1 SUI`, distribution `[10000]` (single 100% tier).
**Alice** = admin/publisher: bets group HOME + Final HOME → score `14`, rank 1,
claims the whole pot. **Bob** = fresh faucet-funded address: bets group AWAY →
score `0`, rank 2, nothing to claim.

### API surprise

`competition::freeze_for_testing` (used by the Move test fixtures) is
`#[test_only]` and therefore **not** callable from a published package. The
runner uses the real publishable path — `create_competition(&BookieCap, teams,
rounds, matches, bracket, ctx)`, which freezes the `Competition` internally —
with the component vectors assembled in-PTB from the public `new_team` /
`new_round` / `new_match` constructors via `--make-move-vec`. The `bracket`
argument is an **empty** `vector<BracketRef>` (the Final's slots are seeded by
`submit_group_results`' `seeding` arg, not by `BracketRef` auto-population — see
the deferred-coverage note above). No Move source change was required.

## Run log (passing)

```
===================================================================
World Cup Pool — localnet lifecycle integration (cycle C4)
===================================================================
Localnet RPC : http://127.0.0.1:9000
Admin address: 0xfa48ce61314393474915fa05cb757810a6b8aab1c3c11b4b1d265b4cdccd9bed

--- Phase 1: publish package -------------------------------------
package id  : 0xa86c3fb6853c93a76587b387c2b4f6e0b2d8904195c669d3ca373b0e1b21234a
BookieCap   : 0x51de167f656d4f310b6d147890770c8c115fdf674de19501e9492494537be9b4

--- Phase 2: create + freeze Competition -------------------------
clock now=1780567504485  group_kickoff=1780571104485  final_kickoff=1780574704485
Competition : 0xf7d98148079236cc5d1bb64b54e8127ed836ee1b016197904f68b867cfdbb0d4
[T-C4-01] competition_owner=Immutable expected=Immutable OK
[T-C4-01] team_count=2 expected=2 OK
[T-C4-01] round_count=2 expected=2 OK
[T-C4-01] match_count=2 expected=2 OK
[T-C4-01] schema_version=1 expected=1 OK

--- Phase 3: create_pool<SUI> ------------------------------------
Pool        : 0xc3860bdadeed1c36e48ecf9af3a686485494ec7fbabc58222b3b873042bf17c2
PoolCap     : 0x64ae209021fe8a2668c59af775fdadca7d728a45906e7b506e55194c709e896b
[T-C4-02] pool_owner=Shared expected=Shared OK
[T-C4-02] poolcap_owner=0xfa48ce61314393474915fa05cb757810a6b8aab1c3c11b4b1d265b4cdccd9bed expected=0xfa48ce61314393474915fa05cb757810a6b8aab1c3c11b4b1d265b4cdccd9bed OK

--- Phase 4: set_entry_fee + set_distribution --------------------
[T-C4-03] entry_fee=100000000 expected=100000000 OK
[T-C4-03] distribution=10000 expected=10000 OK

--- Phase 5: register two participants ---------------------------
BOB address : 0xf10f0caa2f6a39569560bd218df6362bc42dba42b0bb30d473f919c880545ea6
[T-C4-04] pot_value=200000000 expected=200000000 OK
[T-C4-04] participant_count=2 expected=2 OK

--- Phase 6: activate (opens round 0) ----------------------------
[T-C4-05] pool_state=1 expected=1 OK
[T-C4-05] round0_status=1 expected=1 OK

--- Phase 7: place_bet (window open) -----------------------------
[T-C4-06] bets_recorded=2 expected=2 OK
[T-C4-06] alice_group_selection_home=0 expected=0 OK
    (closed-window rejection check)
[T-C4-06] late_bet_rejected_EWindowClosed_104 OK

--- (AC-003) config locked after activate ------------------------
[T-C4-03] set_entry_fee_after_activate_rejected_ENotConfiguring_2 OK

--- (AC-003) privileged op rejects the WRONG cap -----------------
[T-C4-11] set_entry_fee_with_wrong_cap_rejected_EWrongCap_1 OK

--- Phase 8: submit_group_results --------------------------------
[T-C4-07] final_home_slot=0 expected=0 OK
[T-C4-07] final_away_slot=1 expected=1 OK
[T-C4-07] round1_open_after_group=1 expected=1 OK

--- Phase 9: submit_knockout_results -----------------------------
[T-C4-08] alice_score=14 expected=14 OK
[T-C4-08] bob_score=0 expected=0 OK

--- Phase 10: conclude -------------------------------------------
[T-C4-09] pool_state_concluded=2 expected=2 OK
[T-C4-09] alice_rank=1 expected=1 OK
[T-C4-09] bob_rank=2 expected=2 OK
    alice_share=200000000 bob_share=0 sum=200000000 pot=200000000
[T-C4-09] sum_shares_le_pot OK
[T-C4-09] alice_share_full_pot=200000000 expected=200000000 OK
[T-C4-09] bob_share_zero=0 expected=0 OK

--- Phase 11: claim ----------------------------------------------
    pot_before=200000000 pot_after=0 claimed=200000000
[T-C4-10] claimed_amount_eq_share=200000000 expected=200000000 OK
[T-C4-10] alice_has_claimed=true expected=true OK
[T-C4-10] claimed_le_pot_before OK
[T-C4-10] double_claim_rejected_EAlreadyClaimed_14 OK

===================================================================
PASS — all 33/33 assertions passed
package id (this run): 0xa86c3fb6853c93a76587b387c2b4f6e0b2d8904195c669d3ca373b0e1b21234a
===================================================================
```

Environment: sui 1.69.2, localnet chain id `4734afa8` (RPC `127.0.0.1:9000`,
faucet `127.0.0.1:9123`). **33 assertions** across 11 `T-C4` tests
(AC-001 … AC-010, plus the T-C4-11 unauthorized-cap rejection under AC-003),
runner exit status `0`. The three negative paths (T-C4-06 closed window,
T-C4-03 config-locked, T-C4-10 double-claim) plus the new T-C4-11 wrong-cap
path each assert the **exact** Move abort code (104, 2, 14, 1 respectively).
