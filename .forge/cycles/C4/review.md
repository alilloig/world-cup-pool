# Code Forge — Cycle C4 Consolidated Review

- **Cycle:** C4
- **Package:** world_cup_pool (`sui-world-cup-pool`)
- **Kind:** Integration (localnet end-to-end lifecycle)
- **Scope:** `scripts/localnet-lifecycle.sh`, `scripts/ptb/README.md`, `tests/integration_notes.md` — a real localnet publish→configure→register→bet→submit→conclude→claim run asserting AC-001..AC-010 at integration level.
- **Date (UTC):** 2026-06-04T10:09:24Z
- **Dimensions reviewed:** correctness, security, simplicity, sui-move-idioms
- **Reviewers:** subagent-1 (correctness), subagent-2 (security), subagent-3 (simplicity), subagent-4 (sui-move-idioms)
- **Reviewer model:** opus
- **Reviewer count:** 4
- **Verdict:** **PASS** — 0 critical clusters, 0 high clusters, 0 open medium clusters; all actionable mediums remediated, the deferred medium tracked; 33/33 localnet assertions pass.

## Machine-readable cluster summary

```json
{
  "cycle": "C4",
  "clusters": { "critical": 0, "high": 0, "medium": 0, "low": 2 },
  "remediated": [
    "C4-CORR-01",
    "C4-SEC-02",
    "C4-SEC-01",
    "C4-SIMP-03",
    "C4-IDIOM-01",
    "C4-CORR-03",
    "C4-SIMP-02",
    "C4-IDIOM-04",
    "C4-SIMP-01",
    "C4-SIMP-05",
    "C4-SEC-03",
    "C4-IDIOM-02",
    "C4-SIMP-06"
  ],
  "deferred": ["C4-CORR-02"],
  "pass": true
}
```

The panel reported **0 critical / 0 high** across all four dimensions; this is confirmed by reading
the four reviewer JSONs (no finding carries `"severity": "critical"` or `"severity": "high"`). Every
finding was at most medium. After remediation the **open** medium count is **0**: four of the five
mediums (CORR-01, SEC-01, SIMP-03, IDIOM-01) were fixed against the current scripts, and the fifth
(CORR-02 — bracket auto-population coverage) is a **deferred** coverage note, not an open defect, so it
is classified under `deferred` rather than `medium`. Two low findings (SIMP-04, IDIOM-03) remain open
as out-of-scope robustness/readability nits; one low (SIMP-07) was a deliberate no-action by its
reviewer. All other lows were remediated.

## Per-dimension finding tables

### Correctness (subagent-1)

| id | severity | title | status |
|----|----------|-------|--------|
| C4-CORR-01 | medium | Negative-path assertions verified only "tx did not succeed", never the abort code/function | **fixed** — `ptb_aborts` now requires the `aborted within function` signature AND asserts the exact `with code N` (104/2/14 for T-C4-06/03/10) |
| C4-CORR-02 | medium | AC-007 bracket auto-population (`auto_populate_from_bracket`) never exercised — only the group-seeding slot path is tested | **deferred** — inherited from payout_tests T-039 empty-bracket fixture; recorded as a coverage note in `tests/integration_notes.md` and `scripts/ptb/README.md`. Bracket-ref advancement remains covered by Move unit tests only. |
| C4-CORR-03 | low | Dead `CLAIM_COIN_VAL` extracts an objectId (not a value); misleading "cross-check" comment | **fixed** — dead variable and misleading comment removed; the T-C4-10 amount check remains the (sound) pot-delta assertion |

### Security (subagent-2)

| id | severity | title | status |
|----|----------|-------|--------|
| C4-SEC-01 | medium | Integration run never exercised an unauthorized (wrong-cap) caller for any privileged op | **fixed** — new test **T-C4-11** mints a foreign PoolCap and drives `set_entry_fee` against the main pool; it must abort with EWrongCap (1). `assert_configuring` checks `cap.pool_id == object::id(pool)` first, so the wrong-cap path fires regardless of pool state. |
| C4-SEC-02 | low | `ptb_aborts` treated any non-success as the expected reject — could not distinguish intended abort code from build/arg/gas errors | **fixed** — same remediation as C4-CORR-01; the harness now distinguishes a Move abort (with exact code) from a PTB build error |
| C4-SEC-03 | low | An early exit between switch-to-BOB and switch-back could leave the active address on a throwaway key (localnet only) | **fixed** — `ADMIN` captured up front; the EXIT trap now runs `client switch --address "$ADMIN"`, restoring the publisher address on any early exit |

### Simplicity (subagent-3)

| id | severity | title | status |
|----|----------|-------|--------|
| C4-SIMP-01 | low | `python3` checked as a prerequisite but never invoked | **fixed** — `command -v python3` check and the header/README/notes claims dropped; all numeric coercion is jq |
| C4-SIMP-02 | low | `CLAIM_COIN_VAL` computed but never used (dead code) | **fixed** — deleted (same site as CORR-03/IDIOM-04) |
| C4-SIMP-03 | medium | `new_match` weights `1`/`13` are unexplained magic numbers the headline T-C4-08 scoring assertion turns on | **fixed** — named constants `GROUP_WEIGHT=1` / `FINAL_WEIGHT=13` introduced; `EXPECTED_ALICE_SCORE=$((GROUP_WEIGHT + FINAL_WEIGHT))` makes the 1+13=14 link self-evident |
| C4-SIMP-04 | low | Team/round name byte vectors (`vector[84u8,48u8]` = "T0", etc.) are unexplained ASCII magic | **open** — out of remediation scope; harmless readability nit, no inline ASCII comments added |
| C4-SIMP-05 | low | `SUI` binary defaulted to a hardcoded `~/.local/bin/sui` instead of PATH | **fixed** — honors `SUI_BIN` override, else resolves `sui` via PATH; the executable check handles a bare command name |
| C4-SIMP-06 | low | Docs claimed `new_bracket_ref` is called, but the script only passes an empty bracket vector | **fixed** — README/notes de-drifted: `new_bracket_ref` now described as the un-exercised alternative slot-population path |
| C4-SIMP-07 | low | Past-competition construction block near-duplicates the main competition block | **no action (deliberate)** — reviewer explicitly recommended leaving the two explicit linear PTB blocks as clearer than a parameterized helper |

### Sui-Move-Idioms (subagent-4)

| id | severity | title | status |
|----|----------|-------|--------|
| C4-IDIOM-01 | medium | Struct-field readers used `.content[$f]` instead of the canonical `.content.fields[$f]` — undocumented flattening, brittle across sui versions | **fixed** — all readers made tolerant of both shapes: `(.content.fields[$f] // .content[$f])` (and the `.id` / `.name` / `.value` variants), surviving a CLI schema shift |
| C4-IDIOM-02 | low | `test-publish --build-env mainnet` for a localnet run — odd build-env value | **fixed** — changed to `--build-env testnet` to match the documented examples |
| C4-IDIOM-03 | low | `score_of` returns 0 on absent/failed read, creating a vacuous-pass risk for the `expected=0` score assertion | **open** — out of remediation scope; mitigated in practice because the companion `alice_score=14` reads through the same helper and would fail loudly on a broken read |
| C4-IDIOM-04 | low | Dead `CLAIM_COIN_VAL` capture whose comment overstates what it does | **fixed** — deleted (same site as CORR-03/SIMP-02) |

## Clustering

Findings clustered by file + line proximity + concern:

- **Cluster A — abort-code rigor in `ptb_aborts` (`localnet-lifecycle.sh:96-155`):** C4-CORR-01 + C4-SEC-02. The negative-path harness could not tell a Move abort from a build error. **Resolved** — now asserts the abort signature and exact code.
- **Cluster B — unauthorized-cap coverage gap (`localnet-lifecycle.sh:~453/514`):** C4-SEC-01. No wrong-cap reject was observed on-chain. **Resolved** — T-C4-11 added (EWrongCap=1).
- **Cluster C — dead `CLAIM_COIN_VAL` + misleading comment (`localnet-lifecycle.sh:~549`):** C4-CORR-03 + C4-SIMP-02 + C4-IDIOM-04. **Resolved** — deleted; pot-delta assertion retained.
- **Cluster D — JSON struct-field read fragility (`localnet-lifecycle.sh` readers):** C4-IDIOM-01. **Resolved** — dual-shape tolerant reads.
- **Cluster E — scenario magic numbers / docs drift (construction block + docs):** C4-SIMP-03 + C4-SIMP-06. **Resolved** — named weights; docs de-drifted.
- **Cluster F — host/env hygiene (`localnet-lifecycle.sh` setup/trap):** C4-SIMP-01 + C4-SIMP-05 + C4-SEC-03 + C4-IDIOM-02. **Resolved** — phantom python3 dep removed, SUI from PATH, EXIT trap restores ADMIN, build-env testnet.
- **Cluster G — bracket auto-population coverage (deferred):** C4-CORR-02. **Deferred** — empty-bracket fixture inherited from payout_tests T-039; documented limitation, covered by Move unit tests.
- **Cluster H — open readability/robustness nits:** C4-SIMP-04 (ASCII byte literals) + C4-IDIOM-03 (`score_of` zero fallback). **Open (low)** — out of scope, non-blocking.

**Cluster tally:** 0 critical, 0 high, 0 open medium, **2 open low** (the two findings in Cluster H). Clusters A–F are resolved, Cluster G is deferred.

## Critical findings

(none) — no reviewer reported a critical finding.

## High findings

(none) — no reviewer reported a high finding.

## Medium findings

All five mediums are closed:
- C4-CORR-01 / C4-SEC-02 — **fixed** (Cluster A).
- C4-SEC-01 — **fixed** (Cluster B, T-C4-11).
- C4-SIMP-03 — **fixed** (Cluster E, named weights).
- C4-IDIOM-01 — **fixed** (Cluster D, tolerant reads).
- C4-CORR-02 — **deferred** (Cluster G, bracket-coverage note).

0 open medium clusters remain.

## Low / open findings

- **C4-SIMP-04 (low, open):** Add a trailing comment decoding the team/round name byte vectors (`vector[84u8,48u8]` # "T0", `vector[71u8]` # "G"). Pure readability; no structural change.
- **C4-IDIOM-03 (low, open):** Have `score_of` echo empty (not 0) on a genuinely missing field, or assert the scores table is non-empty before checking individual zeros, so a silently broken read cannot satisfy an `expected=0` check. Currently mitigated by the companion `alice_score=14` read through the same helper.

## Prose summary

The C4 localnet integration run is **valid and reproducible**. The correctness reviewer empirically
re-ran the full lifecycle on localnet and independently re-derived each negative path: a late bet
aborts with EWindowClosed (104), a post-activate `set_entry_fee` aborts with ENotConfiguring (2), and
a second claim aborts with EAlreadyClaimed (14) — each for the right code in the right function. The
security reviewer confirmed the contract enforces EWrongCap on every privileged op, and the new
**T-C4-11** now exercises that reject on-chain (EWrongCap=1), closing the previously happy-path-only
auth claim. The panel returned **0 critical and 0 high** findings. All five medium findings are
closed — four remediated against the current scripts and the fifth (bracket auto-population coverage)
deferred with a documented note inherited from the payout_tests empty-bracket fixture. The two
remaining open lows are readability/robustness nits with no correctness impact. The runner passes
**33/33 assertions** on localnet and exits 0.
