# Cycle C5 — Testnet publish + FIFA 2026 seed (AC-011)

Real testnet execution. Active env `testnet`, deployer
`0xfa48ce61314393474915fa05cb757810a6b8aab1c3c11b4b1d265b4cdccd9bed`.

## Deliverables
- `scripts/testnet-publish.sh` — persistent `sui client publish --json`, captures
  packageId + BookieCap + UpgradeCap, writes `cycles/C5/publish.json` (dual to
  `.forge/cycles/C5/green/publish.json`). Idempotent-ish via `REUSE_PACKAGE_ID`.
- `scripts/seed-fifa2026.sh` — builds the FIFA 2026 competition in ONE PTB,
  creates the SUI pool, configures fee + distribution, exports
  `frontend/src/config/deployment.json`.
- `frontend/src/config/deployment.json` — frontend config (top-level `packageId`
  and `poolId`, plus all six IDs + UpgradeCap custody + competition metadata).

## On-chain IDs (testnet)
| Item | ID |
|---|---|
| packageId    | `0x4524ba294efec1f9be04a49f6b5452e999e01ce3340c9830da85809c7c09483a` |
| Competition  | `0xb28da71f452dd73b9bbb2799cef050800dda93574ab806bc133e3ab31d841b08` (Immutable) |
| Pool<SUI>    | `0x52ee10fdb3250f7921c91030bd9c8615c45636b4d0c9b78f1d1213f039cc7ea5` (Shared) |
| PoolCap      | `0x4263d9aeb8cbd1d4419e51373fae69725ded23096f578e7defba0985c0c97858` (owned by deployer) |
| BookieCap    | `0x0b0dccde717584a7d3be491a51739dea552049d03ab965fc670bf06589bf1758` (owned by deployer) |
| UpgradeCap   | `0x75cb44f5933527e8e5e201bdea0bd38b3c95ca34848291b38be06215585b236b` (custody: deployer) |

## Transaction digests
- publish:            `3HUPBUJJvTqTiBnif6mqXRY3CFHNgNfJSFZKGpbKqGaS`
- create_competition: `Cdsz7TK8ofrxrF9RDjg7rMmbLkJsVaFAQ7hbD9ty5pdu`
- create_pool:        `8gF664rsJvVTcTsEZqnCP7BfWC7RfM5NNNwJxBjv6LRZ`
- configure (fee+dist):`G2jad2n4ABoPoZx1RZ2CpK2bxintTQbZsNJRsKTDfPUd`

## PTB-scale outcome — SINGLE PTB WORKED, no split needed
The create_competition PTB was built programmatically in bash (loops appending to
a `--move-call`/`--assign` arg array): 48 `new_team` + 6 `new_round` +
103 `new_match` + 30 `new_bracket_ref` + 4 `--make-move-vec` + 1
`create_competition` ≈ 192 PTB commands. It executed in ONE transaction
(digest `Cdsz7TK8...`) on the FIRST attempt with `--gas-budget 500000000`. No
command-count or size limit was hit; no split was required. (The script's
"~1440" print counts bash array entries incl. flags, not PTB commands.) All
make-move-vec inputs were in the same PTB as create_competition, as required;
the Competition was constructed and frozen (Immutable owner verified).

## FIFA 2026 structure (verified on-chain: 48 teams / 6 rounds / 103 matches)
- 48 teams `T00`..`T47` (ASCII byte-encoded names).
- 12 groups of 4, round-robin order `(0,1)(2,3)(0,2)(1,3)(0,3)(1,2)` on each
  local quartet -> 72 group matches (round 0 "Group" knockout:false weight 1).
- Rounds: 0 Group(false) 1 R32(true) 2 R16(true) 3 QF(true) 4 SF(true) 5 Final(true).
- Matches 72..102 are knockout placeholders with both slots = no_team() sentinel
  (filled later via seeding/bracket): R32 16 (w2), R16 8 (w3), QF 4 (w4),
  SF 2 (w5), Final 1 (w6).
- 30 bracket refs wiring winners forward: R32->R16 (16), R16->QF (8), QF->SF (4),
  SF->Final (2). No third-place match.
- kickoff_ms: base = now + 1 day, +1h per match (plausible future timestamps).

## Pool config
- entry_fee = 100000000 MIST (0.1 SUI demo fee).
- distribution = [5000, 3000, 2000] bps (50/30/20, sums to 10000).

## activate — SKIPPED (intentional)
`activate` was NOT called. AC-011 requires only publish + seed (competition +
pool + config) + export. The pool is left in the `Configuring` state so the
frontend cycles (C6+) and the C9 e2e can drive register -> activate -> bet ->
conclude -> claim against a clean, un-activated pool. The script supports
`ACTIVATE=1` to opt in; left at default 0. No abort encountered (not attempted).

## Verification (all 14 assertions green; red had 14/14 fail pre-impl)
- objType field in `sui client object --json` is `.objType` (not `.type`); the
  harness reads owner via `.owner` (string "Immutable"/"Shared" or keyed object).
- Competition: owner Immutable, objType `...::competition::Competition`, 48/6/103.
- Pool: owner Shared, objType `...::pool::Pool<0x2::sui::SUI>`.
- Package resolves (objType == "package").
- verification_cmd: `test -s frontend/src/config/deployment.json &&
  jq -e '.packageId and .poolId' ...` -> true.

## Retries / deviations
- No on-chain retries: publish, create_competition, create_pool, and configure
  each succeeded on the first attempt.
- One harness-only glitch: a verification loop initially used a bash var named
  `UID` (a special shell variable) which triggered a "failed to change user ID"
  error; renamed to `UCID` and re-ran — purely a test-harness fix, no on-chain
  impact.
