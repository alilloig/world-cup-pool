# Localnet lifecycle integration runner

`../localnet-lifecycle.sh` publishes the `world_cup_pool` package to a running
**localnet** and PTB-drives the **entire competition lifecycle** end-to-end —
publish → freeze Competition → create Pool → configure → register → activate →
bet → submit results → score → conclude → claim — asserting on real on-chain
state at every step. It is the executable proof for Code Forge cycle **C4**
(integration), covering acceptance criteria **AC-001 … AC-010**.

## Prerequisites

| Requirement | Notes |
|---|---|
| `sui` CLI | tested with 1.69.2. Resolved from `PATH` by default; override with `SUI_BIN=/path/to/sui`. |
| `jq` | JSON parsing. |
| Running localnet | RPC at `http://127.0.0.1:9000` with a `localnet` env in `sui client envs`. |
| Faucet | `http://127.0.0.1:9123` (`POST /v1/gas`) — used to fund the admin and the generated second participant. |
| Funded active address | the script funds extra addresses from the faucet automatically. |

The script `sui client switch --env localnet` itself, so you do **not** need to
switch beforehand. It restores the active address to the admin between
participant transactions.

## Run it

```bash
bash scripts/localnet-lifecycle.sh
```

Exit code is `0` only if **every** assertion passes. Each assertion prints a
numbered line, e.g. `[T-C4-04] pot_value=200000000 expected=200000000 OK`, and a
`PASS — all N/N assertions passed` summary is printed at the end. On any
mismatch the script prints expected-vs-actual and exits non-zero.

## How the package ID is captured

The package defines no `published-at` and no `localnet` environment in
`Move.toml`, so the runner publishes with:

```bash
sui client test-publish --build-env testnet --pubfile-path <tmp>/pub.localnet.toml --json
```

- `test-publish` makes a **real** on-chain publication using ephemeral
  dependency addresses (the CLI's recommended path for a localnet with no
  `[environments]` entry). It runs the module `init`, minting the singleton
  `BookieCap` to the publisher.
- `--build-env testnet` resolves the framework (`Sui`, `MoveStdlib`) bytecode
  (any built-in build env works on localnet since the deps are published with
  ephemeral addresses; `testnet` is used as the closest-to-localnet default);
  `--pubfile-path <tmp>/...` writes the publication record into a **throwaway
  temp file** (cleaned up on exit), which keeps every run idempotent — a fresh
  package id each time, and nothing written into the repo tree.

The package id is then read from the `--json` output:

```bash
jq -r '.objectChanges[] | select(.type=="published") | .packageId'
```

and created objects (`BookieCap`, `Pool`, `PoolCap`, `Competition`) are matched
by `objectType` substring against `objectChanges[].type == "created"`.

## Reading on-chain state

`sui client ptb --dev-inspect` does **not** emit machine-readable return values
(it ignores `--json` and prints a human table), so the runner reads state
directly from object JSON instead:

- **Pool struct fields** (`entry_fee`, `state`, `current_round`,
  `participant_count`, `distribution`, `pot`) are inlined in
  `sui client object <pool> --json` under `.content`.
- **Table-backed maps** (`scores`, `payouts`, `slots`, `bets`) are Sui
  `Table`s; each entry is a dynamic field under the table's UID. The runner
  lists them with `sui client dynamic-field <table-id> --json` and fetches each
  field object, matching by its decoded `.content.name` key.
- `round_status` is computed in shell from `state` + `current_round` (mirrors
  `pool::round_status`).

## What each phase does

| Phase | Move call(s) | Assertion(s) | AC |
|---|---|---|---|
| 1 Publish | `test-publish` (runs `init`) | package id + `BookieCap` captured | AC-001 |
| 2 Competition | `new_team`/`new_round`/`new_match` → `make-move-vec` → `create_competition` (freezes) | `T-C4-01` owner=Immutable, team/round/match counts, version | AC-001 |
| 3 Create pool | `create_pool<SUI>` (+ transfer returned `PoolCap` to sender) | `T-C4-02` Pool=Shared, PoolCap address-owned by admin | AC-002 |
| 4 Configure | `set_entry_fee`, `set_distribution` | `T-C4-03` fee + distribution readback | AC-003 |
| 5 Register | `split-coins gas` → `register<SUI>` for admin + a generated 2nd address | `T-C4-04` pot==2·fee, participant_count==2 | AC-004 |
| 6 Activate | `activate<SUI>(pool, cap, 0x6)` | `T-C4-05` state==Active, round 0 Open | AC-005 |
| 7 Bet / lock | `place_bet<SUI>` (window open); a throwaway pool with a **past** kickoff proves the closed-window reject; a post-activate `set_entry_fee` proves config-lock | `T-C4-06` bets recorded + late bet rejected; `T-C4-03` config locked | AC-006 / AC-003 |
| 8 Group results | `submit_group_results` (winners + seeding) | `T-C4-07` Final slots seeded `[T0,T1]`, round 1 Open | AC-007 |
| 9 Knockout results | `place_bet` Final + `submit_knockout_results` | `T-C4-08` weighted scores (Alice 14 = 1+13, Bob 0) | AC-008 |
| 10 Conclude | `conclude<SUI>` | `T-C4-09` Concluded, ranks, `sum(shares) ≤ pot`, full-pot share | AC-009 |
| 11 Claim | `claim<SUI>` (+ transfer prize coin); second claim rejected | `T-C4-10` claimed==share, pot drops, double-claim aborts | AC-010 |

## Scenario (mirrors the Move test suite)

Two teams `T0`/`T1`; two rounds — round 0 `Group` (non-knockout, match 0 `T0`
vs `T1`, weight 1), round 1 `Final` (knockout, match 1 slots unpopulated,
weight 13). Group seeding `[T0, T1]` feeds the Final. Entry fee `0.1 SUI`,
single-tier distribution `[10000]` (100%). **Alice** (= admin) bets group HOME
and Final HOME (both correct → score `1 + 13 = 14`, rank 1, claims the whole
pot). **Bob** (= a fresh faucet-funded address) bets group AWAY (wrong → score
`0`, rank 2, nothing to claim). This matches `payout_tests::T-039` so the
expected pot / score / share numbers are derivable and asserted on real
localnet state.

> **Note on `create_competition`:** the Move test fixtures use
> `competition::freeze_for_testing`, which is `#[test_only]` and therefore
> **not** callable from a published package. The runner uses the real public
> path — `create_competition(&BookieCap, …)`, which freezes the `Competition`
> internally — built up from the public `new_team` / `new_round` / `new_match`
> constructors chained through `--make-move-vec`. The `bracket` argument is an
> **empty** `vector<BracketRef>` (mirroring the `payout_tests::T-039` fixture):
> the Final's slots are seeded via `submit_group_results`' explicit `seeding`
> arg, not via `BracketRef` auto-population. Exercising the `new_bracket_ref`
> bracket-driven slot population is a known coverage gap — see
> [`../../tests/integration_notes.md`](../../tests/integration_notes.md).
