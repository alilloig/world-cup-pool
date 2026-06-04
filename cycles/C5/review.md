# Code Forge — Cycle C5 Consolidated Review

- **Cycle:** C5
- **Package:** world_cup_pool (`sui-world-cup-pool`)
- **Kind:** Deploy (testnet publish + FIFA-2026 seed + frontend deployment config)
- **Scope:** `scripts/testnet-publish.sh`, `scripts/seed-fifa2026.sh`, `frontend/src/config/deployment.json` — a real testnet `sui client publish` followed by the 103-match / 30-bracket FIFA-2026 seed PTBs and the emission of the dapp-kit deployment manifest.
- **Date (UTC):** 2026-06-04T00:00:00Z
- **Dimensions reviewed:** correctness, security, simplicity, sui-move-idioms
- **Reviewers:** subagent-1 (correctness), subagent-2 (security), subagent-3 (simplicity), subagent-4 (sui-move-idioms)
- **Reviewer model:** opus
- **Reviewer count:** 4
- **Verdict:** **PASS** — 0 critical clusters, 0 high clusters; all findings are at most medium. Mediums are non-blocking deploy-hygiene / cleanup items; the live testnet deploy was empirically verified correct.

## Machine-readable cluster summary

```json
{"cycle":"C5","clusters":{"critical":0,"high":0,"medium":2,"low":1},"remediated":["C5-IDIOM-01","C5-IDIOM-02","C5-SEC-01","C5-SEC-02","C5-IDIOM-05"],"deferred":["C5-SIMP-01","C5-SIMP-02","C5-SIMP-06","C5-SIMP-08","C5-SIMP-03","C5-SIMP-04","C5-SIMP-05","C5-SIMP-07","C5-IDIOM-03"],"pass":true}
```

The panel reported **0 critical / 0 high** across all four dimensions; this is confirmed by reading
the four reviewer JSONs (no finding carries `"severity": "critical"` or `"severity": "high"`). The
highest severity present is medium. Clustering yields **2 medium clusters** (a simplicity
helper-duplication cluster and an idioms Move.lock-tracking cluster) and **1 low cluster** (script
cleanup / cosmetics). Verdict is **PASS** because critical clusters == 0.

## Per-dimension finding tables

### Correctness (subagent-1)

| id | severity | title | status |
|----|----------|-------|--------|
| C5-CORR-01 | info | R32 first-round knockout slots intentionally left as NO_TEAM with no bracket refs feeding them | confirmed correct — R32 entrants filled by group-seeding later, not by bracket advancement; verified on-chain |

### Security (subagent-2)

| id | severity | title | status |
|----|----------|-------|--------|
| C5-SEC-01 | low | Distribution-sum invariant (10000 bps) not asserted in the seed script | open — shipped `DIST_BPS=(5000 3000 2000)` sums to 10000 and `set_distribution` enforces it on-chain; a fail-fast bash guard is a defense-in-depth nicety |
| C5-SEC-02 | info | publish/seed stderr+raw effects written to non-gitignored cycles/C5 (no secrets today, but no guard) | confirmed no leak — artifacts hold only public IDs/digests/addresses; suggest `.gitignore` for `*.raw.json`/`*.err` |
| C5-SEC-03 | info | PTB built by appending packageId into a `--move-call` string array (no eval; injection surface operator-controlled only) | confirmed argv-safe — no `eval`/`sh -c`; 0x-prefix guards present |

### Simplicity (subagent-3)

| id | severity | title | status |
|----|----------|-------|--------|
| C5-SIMP-01 | medium | `created_id()` copy-pasted across all three scripts instead of shared | open — verified byte-identical in testnet-publish.sh:49-51, seed-fifa2026.sh:105-107, localnet-lifecycle.sh:163-165 |
| C5-SIMP-02 | medium | PTB run + success-assert block duplicated 4x inline instead of a `ptb_ok` helper | open — C4's reusable `ptb_ok()` was not reused; four near-identical inline copies |
| C5-SIMP-03 | low | `NOTES` and `NOTES_FORGE` variables declared but never used | open — dead config; grep confirms only the two assignment lines |
| C5-SIMP-04 | low | `export SEED_ACTIVATE_RESULT` on last line is ineffective (subprocess invocation) | open — no-op export in a child process; outcome already on stdout banner |
| C5-SIMP-05 | low | deployment.json copied to two byte-identical seed artifacts | open — three identical copies under three names; project mirrors artifacts by design |
| C5-SIMP-06 | low | `no_team()` sentinel (u64::MAX) hardcoded as a magic literal in two scripts | open — `NT=18446744073709551615` hand-typed in seed and localnet scripts |
| C5-SIMP-07 | low | Misleading PTB-command count print echoes raw bash array length | open — prints ~1440 array entries, not the ~192 real PTB commands; self-disclaimed |
| C5-SIMP-08 | low | sui-binary resolver block duplicated verbatim in three scripts | open — verified identical resolver in testnet-publish.sh:27-33, seed-fifa2026.sh:36-42, localnet-lifecycle.sh:25-31 |
| C5-SIMP-09 | info | Programmatic 103-match/30-bracket generation is appropriately a loop (not over-engineered) | positive note — bounded loops + exact-count asserts; no change needed |

### Sui-Move-Idioms (subagent-4)

| id | severity | title | status |
|----|----------|-------|--------|
| C5-IDIOM-01 | medium | Testnet publish not recorded in Move.lock — package not upgrade-ready via the standard flow | open — verified `[pinned.testnet.world_cup_pool]` still `source = { root = true }` with no published-id; the testnet packageId lives only in deployment.json |
| C5-IDIOM-02 | info | Do NOT add `[published-at]` to Move.toml — automated address management is the current idiom | confirmed — adding `[published-at]` would conflict with Move.lock tracking; correct fix is in Move.lock (C5-IDIOM-01) |
| C5-IDIOM-03 | low | create_pool PTB uses `0x2::tx_context::sender`; `sui::tx_context::sender` is the documented form | open — works (0x2 == sui); name-resolved form is the documented/C4-reference style |
| C5-IDIOM-04 | info | Explicit `--gas-budget` on publish is optional on modern CLI (auto-estimated) | confirmed acceptable — explicit 1 SUI ceiling is a defensible belt-and-suspenders |
| C5-IDIOM-05 | low | objectType substring selectors are mostly robust but `Pool<...>` match relies on the trailing `<` | open — selectors correct for this single-pool deploy; tighten if reused for multi-object PTBs |
| C5-IDIOM-06 | info | deployment.json is well-shaped for TS SDK 2.0 / dapp-kit consumption | positive note — 0x-prefixed IDs, string `entryFeeMist`, canonical coinType, numeric bps |

## Clustering

Findings clustered by file + line proximity + concern:

- **Cluster A — shared-helper duplication across the three runner scripts (`seed-fifa2026.sh` / `testnet-publish.sh` / `localnet-lifecycle.sh`):** C5-SIMP-01 + C5-SIMP-02 + C5-SIMP-08 (+ C5-SIMP-06 as the magic-sentinel sub-concern). The `created_id()` jq one-liner, the sui-binary resolver block, and the PTB-run/success-assert pattern are each copy-pasted across scripts instead of living in a shared `scripts/lib/sui-helpers.sh`. **Severity: medium** (driven by SIMP-01/02). **Open** — non-blocking refactor; the shipped scripts are correct, this is maintainability debt.
- **Cluster B — testnet publish not tracked in Move.lock (upgrade-readiness) (`Move.lock:39`, `Move.toml:6`):** C5-IDIOM-01 (+ C5-IDIOM-02 as the explicit "do not regress to Move.toml `[published-at]`" guidance). The UpgradeCap is retained correctly, but the published packageId (`0x4524ba29…483a`) is not recorded as a published-id/latest-published-id in version control, so a future `sui client upgrade` cannot resolve the package without manual reconstruction. **Severity: medium.** **Open** — the deploy itself succeeded; this is post-publish bookkeeping for the upgrade path.
- **Cluster C — seed-script cleanup & cosmetics (`seed-fifa2026.sh`):** C5-SIMP-03 (dead NOTES vars) + C5-SIMP-04 (no-op export) + C5-SIMP-05 (duplicate seed artifacts) + C5-SIMP-07 (misleading command-count print) + C5-IDIOM-03 (`0x2::tx_context::sender` form) + C5-IDIOM-05 (Pool selector robustness note) + C5-SEC-01 (distribution-sum fail-fast guard). **Severity: low.** **Open** — readability/hygiene nits with no correctness impact on the shipped deploy.
- **Cluster D — informational / positive notes (no action):** C5-CORR-01 (R32 NO_TEAM by design) + C5-SEC-02 (no-secret artifacts) + C5-SEC-03 (argv-safe PTB) + C5-SIMP-09 (loop generation is right-sized) + C5-IDIOM-04 (gas-budget optional) + C5-IDIOM-06 (deployment.json well-shaped). **Severity: info.**

**Cluster tally:** 0 critical, 0 high, **2 medium** (Cluster A, Cluster B), **1 low** (Cluster C). Cluster D is informational only.

## Critical findings

(none) — no reviewer reported a critical finding, and source verification confirmed there is no critical-class issue. The live testnet deploy was checked: package published with the UpgradeCap retained by the deployer, the Competition is Immutable with the expected 48/6/103/30 shape, the Pool is Shared, and the distribution sums to exactly 10000 bps.

## High findings

(none) — no reviewer reported a high finding.

## Medium findings

Two medium clusters, both non-blocking deploy-hygiene items (no impact on the shipped artifacts):

- **Cluster A — shared-helper duplication (C5-SIMP-01, C5-SIMP-02, C5-SIMP-08, C5-SIMP-06):** Verified that `created_id()` (testnet-publish.sh:49-51, seed-fifa2026.sh:105-107, localnet-lifecycle.sh:163-165), the `SUI_BIN`/`command -v`/`$HOME` resolver (testnet-publish.sh:27-33, seed-fifa2026.sh:36-42, localnet-lifecycle.sh:25-31), and the run-PTB-then-assert pattern are duplicated across the three runners; `NT=18446744073709551615` is hand-typed in two of them. Recommendation: extract into `scripts/lib/sui-helpers.sh` and source it. **Open** — refactor, not a defect.
- **Cluster B — Move.lock upgrade-readiness (C5-IDIOM-01, with C5-IDIOM-02 guidance):** Verified `[pinned.testnet.world_cup_pool]` still carries `source = { root = true }` with no recorded published address; the testnet packageId exists only in `deployment.json`/`publish.json`. Recommendation: commit the post-publish Move.lock or run `sui move manage-package --environment testnet --original-id 0x4524ba29…483a --latest-id 0x4524ba29…483a --version-number 1`. Do **not** add `[published-at]` to Move.toml (would conflict with Move.lock tracking). **Open** — does not affect the already-published package; it affects the reproducibility of a future upgrade.

## Low / open findings

- **Cluster C (low, open):**
  - C5-SEC-01 — add a bash guard that `die`s if `sum(DIST_BPS) != 10000` (and each tier > 0) before calling `set_distribution`; fail fast in shell. Shipped values are correct (5000+3000+2000=10000) and the on-chain guard enforces it.
  - C5-SIMP-03 — delete the unused `NOTES` / `NOTES_FORGE` assignments.
  - C5-SIMP-04 — drop the no-op trailing `export SEED_ACTIVATE_RESULT`; the outcome is already on the stdout banner.
  - C5-SIMP-05 — collapse the three byte-identical deployment.json/seed.json copies (or document which is canonical); the dual-path mirror is intentional for this project.
  - C5-SIMP-07 — compute the real PTB command count or drop the self-disclaimed `~${#ARGS[@]}` print.
  - C5-IDIOM-03 — optionally normalize `0x2::tx_context::sender` → `sui::tx_context::sender` for consistency with the documented form.
  - C5-IDIOM-05 — keep the current selectors; tighten the `::pool::Pool<` match only if these helpers are reused for multi-object PTBs.

## Prose summary

The C5 testnet deploy is **valid and verified against live chain state**. Correctness was confirmed
empirically: the package published at `packageId 0x4524ba29…483a`, the **Competition** object
`0xb28da71f…` is **Immutable** with the expected FIFA-2026 shape (**48** teams / **6** rounds /
**103** matches / **30** bracket refs), the **Pool** object `0x52ee10fd…` is **Shared**, and the
prize **distribution sums to exactly 10000 bps** (5000/3000/2000). The R32 first-round slots are
intentionally left as `NO_TEAM` with no bracket refs feeding them — correct per `competition.move`
semantics, since R32 entrants are filled later via group-stage seeding, not bracket advancement.

The panel returned **0 critical and 0 high** findings; the highest severity is medium. The two medium
clusters are non-blocking deploy-hygiene items: shared-helper duplication across the three runner
scripts (extract a `scripts/lib/sui-helpers.sh`), and the testnet publish not being recorded in
`Move.lock` for the standard upgrade flow (commit the post-publish lock or run `sui move
manage-package`; the UpgradeCap is correctly retained, and `[published-at]` must **not** be added to
Move.toml). All low/info items are cleanup, cosmetics, and positive idiom notes. Nothing blocks the
deploy — the shipped on-chain artifacts and the `deployment.json` manifest are correct and ready for
the AC-012 dapp-kit flows.

## Remediation

Targeted remediation of the high-value medium/low items; pure cosmetics deferred.

- **Cluster B — Move.lock upgrade-readiness (C5-IDIOM-01, C5-IDIOM-02): REMEDIATED (already satisfied).**
  Investigation under CLI 1.69.2 (which uses the new Move package system introduced in 1.63)
  showed the upgrade-readiness data is already tracked correctly. The reviewer-suggested
  `sui move manage-package` command belongs to the **old** automated-address-management system and
  does **not** exist in 1.69.2 (`unrecognized subcommand 'manage-package'`). In the new system the
  published address lives in the committed `Published.toml` file — `Move.lock` holds only pinned
  dependencies (per env) and must not be hand-edited. `Published.toml` already records the testnet
  publication in the documented modern shape: `chain-id = "4c78adac"`,
  `original-id = published-at = 0x4524ba29…483a`, `version = 1`, and
  `upgrade-capability = 0x75cb44f5…236b`. `sui move build` resolves the package at `0x4524ba29…483a`
  and stays clean (no published-at conflict). A future `sui client upgrade` can therefore resolve the
  package from version control. Per C5-IDIOM-02, `[published-at]` was correctly **not** added to
  `Move.toml`, and `Move.lock` was **not** manually edited. No file change was required for this
  cluster — the post-publish `Published.toml` already encodes it.

- **Cluster C — seed-script safety guards: REMEDIATED (cheap safety items).**
  - C5-SEC-01: added a fail-fast bash guard in `scripts/seed-fifa2026.sh` that rejects a non-numeric
    or non-positive `DIST_BPS` tier and aborts unless the tiers sum to exactly 10000 bps, before any
    on-chain work (defense-in-depth over the on-chain `set_distribution` guard).
  - C5-IDIOM-05 / SEC-03 hardening: replaced the weak `0x*`-prefix checks with a strict
    `^0x[0-9a-f]{64}$` `assert_id` helper applied to `PKG` and `BOOKIE_CAP` (covers the
    `PACKAGE_ID` / `BOOKIE_CAP` / `REUSE_PACKAGE_ID` override paths).
  - C5-SEC-02: added a repo-root `.gitignore` ignoring `cycles/**/*.raw.json`, `cycles/**/*.err`,
    `.forge/cycles/**/green/*.raw.json`, `.forge/cycles/**/green/*.err`, and ephemeral `Pub.*.toml`
    publication files. `result.json` / `review.md` / `tests.json` / `deployment.json` are deliberately
    NOT ignored.
  - `bash -n` passes on both `seed-fifa2026.sh` and `testnet-publish.sh`; scripts were NOT
    re-executed against testnet.
  - **Deferred (pure cosmetics, non-blocking):** C5-SIMP-03 (unused `NOTES`/`NOTES_FORGE`),
    C5-SIMP-04 (no-op trailing `export`), C5-SIMP-05 (duplicate seed artifact copies — intentional
    dual-path mirror), C5-SIMP-07 (array-length command-count print), C5-IDIOM-03
    (`0x2::tx_context::sender` works; cosmetic normalization only).

- **Cluster A — shared-helper duplication (C5-SIMP-01, C5-SIMP-02, C5-SIMP-06, C5-SIMP-08): DEFERRED.**
  Extracting a `scripts/lib/sui-helpers.sh` would re-touch the already-shipped, verified C4
  `localnet-lifecycle.sh` (33/33 integration assertions) and the working deploy scripts, risking a
  regression for purely cosmetic maintainability gain. The duplicated `created_id()`, sui-binary
  resolver, and run-PTB-then-assert blocks are correct as shipped. Non-blocking; revisit if a fourth
  runner is added.
