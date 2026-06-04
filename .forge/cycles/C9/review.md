# Cycle C9 — consolidated review

## Executive summary
The C9 deliverable is the end-to-end lifecycle run of the deployed dapp,
recorded in `e2e/run-lifecycle.md` and `e2e/results.md`. All four
reviewers (correctness, simplicity, security, sdk2-dappkit-idioms) returned
**pass** with zero critical findings. The PASS scenarios (E-001/E-004/E-006)
are backed by concrete live evidence; the PARTIAL scenarios
(E-002/E-003/E-005/E-007) state the precise `CONFIGURING`-pool blocker and
fall back honestly to verified UI gating + on-chain Move asserts + a real
54/54-passing test suite. Security confirmed every claimed property maps to
a genuine on-chain assert (EWrongCap / ENotConcluded / EAlreadyClaimed /
ENothingToClaim) and that no UI-only gate is sold as on-chain enforcement;
no secrets leaked. One real `medium` defect stands: `decodeName` returns the
gRPC base64-projected `vector<u8>` name verbatim, so round/team labels render
as base64 — cosmetic, display-only, explicitly scoped out of C9. No critical
clusters: the cycle passes the zero-critical gate.

## Cluster summary
- critical: 0
- high: 0
- medium: 1
- low: 7
- info: 6

## Critical findings
(none)

## High findings
(none)

## Medium findings

### C001 — `decodeName` returns the gRPC base64 string verbatim — names render as base64
- **Location:** `frontend/src/lib/competition.ts:63-78` (string branch, line 64).
- **Categories:** sdk2-dappkit-idioms · **Source id:** R4-001
- **Agreement:** 1 reviewer · **Confidence:** high · **Verification:** confirmed.
- **Evidence (verbatim):**
  > `function decodeName(v: unknown): string {\n  if (typeof v === 'string') return v;  // <- returns base64 verbatim\n  if (Array.isArray(v)) { ... new TextDecoder().decode(bytes) ... }`
- **Description:** The SDK 2.0 gRPC `core.getObject({ include: { json: true } })`
  projection encodes a Move `vector<u8>` field (round/team `name`) as a
  base64-encoded string, not UTF-8. `decodeName` short-circuits on
  `typeof v === 'string'` and returns the value verbatim, so a name arriving
  as `"R3JvdXA="` renders as-is instead of decoding to `"Group"`. The
  function's own doc comment (line 60) anticipates a "base64-ish wrapper" but
  the string branch never base64-decodes — it only decodes the array/byte-list
  shape. The e2e run (results.md, E-001/E-003) observed exactly this: labels
  render as `R3JvdXA=`, `VDAw`, `UjMy`, `RmluYWw=`.
- **Verification note:** Opened `competition.ts:55-78`. Confirmed line 64
  `if (typeof v === 'string') return v;` returns the raw string with no base64
  decode, while the `Array.isArray(v)` branch (65-72) correctly runs bytes
  through `TextDecoder`. The gRPC-JSON projection of byte vectors is the
  actually-returned shape, so the string branch is the one that fires in
  production — the gap is real. Severity re-derived as **medium**: a bug the
  user hits under the normal gRPC read path, but purely cosmetic (display-only,
  no on-chain/escrow/authorization implication) and explicitly scoped out of
  C9 by the recorded run. Not high (does not break a flow), not low (it is a
  genuine wrong-rendering on the default path).
- **Recommendation:** In the string branch, attempt a base64 decode before
  falling back: decode with `fromBase64` (`@mysten/sui/utils`) / `atob`, run
  bytes through `new TextDecoder('utf-8', { fatal: false })`, and return the
  decoded text only if it round-trips to valid UTF-8; otherwise return the
  original string. File as a tracked follow-up, not a C9 blocker.

## Low / info findings

### Low

- **C002 (low, security+correctness · R3-002, R1-003)** —
  `frontend/src/components/AdminPanel.tsx:92` admin panel fails **open**: the
  ownership gate hides controls only on a definitive `isOwner === false`. On a
  PoolCap-owner read failure or a non-`AddressOwner` cap, `isOwner` is set to
  `null` and the ResultsForm + Conclude controls render to any connected wallet
  with only a textual caveat (`if (!account || isOwner === false) return null;`).
  Non-exploitable — the on-chain `EWrongCap` assert is the true authorization
  boundary, so a non-holder's submit/conclude tx aborts. Defense-in-depth /
  misleading-UI gap; the live E-004 exercised only the definitive-false path,
  not this null fallback. Recommendation: fail closed (hide/disable on the
  null/unknown branch).
- **C003 (low, security · R3-001)** — `e2e/results.md` (E-004, ~lines 129-145)
  labels E-004 PASS / "Live: Yes", but only the **UI gate** (admin section
  hidden for a non-PoolCap wallet) was driven live; the on-chain `EWrongCap`
  **rejection** itself was never submitted to testnet — it is evidence-by-unit-
  test (`submit_results_wrong_cap_rejected`). The security characterization is
  honest (deliverable names the on-chain assert as "the real backstop"), but
  the "Live: Yes" label slightly overstates what was driven. Recommendation:
  re-label E-004's on-chain column, or submit an actual wrong-cap tx and record
  the abort.
- **C004 (low, correctness · R1-001)** — `e2e/run-lifecycle.md §4` mis-states
  *why* `activate` succeeds: the runbook says the distribution `[5000,3000,2000]`
  is non-empty and "sums to 10000". On-chain `activate` (`sources/pool.move:228-240`)
  only asserts non-empty + `dist_sum > 0` (`ENoDistribution`); the sum==10000
  invariant is enforced at set-distribution time, not at activate. Conclusion is
  correct but the cited reason is imprecise. Recommendation: reword to "non-empty
  and sum > 0".
- **C005 (low, correctness · R1-002)** — `e2e/results.md §E-002` attributes the
  exact-fee guarantee to "gas split in `buildRegisterTx`". The on-chain guarantee
  is the assert `payment.value() == pool.entry_fee` (`EWrongFee`,
  `sources/pool.move:246`); the PTB coin split merely constructs a coin of the
  right value. Correct on-chain, but blurs which layer enforces. Recommendation:
  clarify the chain enforces via `EWrongFee`.
- **C006 (low, simplicity · R2-001)** — `e2e/run-lifecycle.md §1` + `e2e/results.md`
  header: full package/pool/competition/cap IDs, entry fee, prize split, and
  admin address are transcribed verbatim into both markdown files while
  `frontend/src/config/deployment.json` is the authoritative source. Triple-
  sourcing; a future redeploy silently desyncs both markdown copies.
  Recommendation: keep deployment.json as single source of truth; replace the
  inline ID table with a one-line pointer + run-specific facts only.
- **C007 (low, simplicity · R2-002)** — the `CONFIGURING`-blocks-tx-flows
  rationale is restated 4-6 times across `e2e/results.md` ("Decisive run-time
  facts", each PARTIAL scenario's "Not driven (blocker)") and `run-lifecycle.md §6`.
  Recommendation: state the blocker + honest-fallback policy once, then have each
  PARTIAL scenario reference it tersely and list only its scenario-specific
  covering tests.
- **C008 (low, simplicity · R2-003)** — `e2e/results.md` E-001..E-007 scenario
  reporting lacks one uniform template: PASS sections use ad-hoc prose/tables,
  PARTIAL sections use bespoke heading sets applied unevenly. Recommendation:
  adopt one fixed sub-structure (Driven / Observed / Blocker / Backing tests)
  for every E-NNN section.

### Info

- **C009 (info, all-lenses · R1-004, R2-004, R3-005, R4-002)** — unanimous
  4-reviewer confirmation that the C001-cycle fix `key={pool.currentRound}` at
  `frontend/src/components/AdminPanel.tsx:145` is the simplest, most idiomatic,
  security-neutral-to-positive React state-reset: it reuses an existing field,
  adds zero state, forces remount + re-runs `ResultsForm`'s lazy `winners`/
  `seeding` initializers on round advance, and is preferable to a reset-via-
  `useEffect` anti-pattern. No action — positive confirmation.
- **C010 (info, simplicity · R2-005)** — test counts hardcoded as magic numbers
  in prose (`54/54` ~4x, `103 matches` several times) across both e2e files.
  Run-snapshot facts so defensible, but rot-prone. Recommendation: cite `54/54`
  once and reference it elsewhere.
- **C011 (info, security · R3-003)** — positive confirmation: every security
  property the e2e claims maps to a real on-chain assert in `sources/pool.move`
  (admin gating via `EWrongCap` cap-by-ID; claim state-gated `ENotConcluded`;
  double-claim blocked by `claimed` flag set before coin split `EAlreadyClaimed`;
  non-winner/unregistered `ENothingToClaim`; division dust stays in `Balance<T>`).
  No UI-only gate sold as on-chain enforcement. No action.
- **C012 (info, security · R3-004)** — positive confirmation: no mnemonics, seed
  phrases, private keys, or recovery material in either e2e file; all `0x…`
  strings are public on-chain IDs/addresses/digests. No action.
- **C013 (info, correctness · R1-005)** — positive confirmation: independently
  verified the load-bearing facts — `54/54` matches exactly 54 `#[test]` fns,
  all deployment IDs match `deployment.json`, base64 labels decode as claimed,
  Move abort codes and the `-60s` window math match source, frontend draw/
  knockout gating and disabled-hint strings are exact. No fabricated PASS, no
  materially false claim. No action.
- **C014 (info, sdk2-dappkit-idioms · R4-003)** — positive confirmation: the
  exercised components + runbook use SDK-2.0-correct dapp-kit-react flows
  (`useDAppKit().signAndExecuteTransaction`, `FailedTransaction`/`Transaction`
  discriminated union, `SuiGrpcClient`, `setSender` only on `simulateTransaction`
  reads) with no stale 1.x idioms or anti-patterns. No action.

## Test & coverage notes
No test-evidence files exist for this cycle (`cycles/C9/tests.json`,
`red.log`, `green.log` are absent) — consistent with an e2e-documentation
cycle whose acceptance is the recorded run plus `test -s e2e/results.md`. The
suite the deliverable leans on for its PARTIAL fallbacks was independently
re-counted by the correctness lens (R1-005): `54/54 #[test]` functions pass
(59 annotations minus 5 `#[test_only]` helpers), and every PARTIAL scenario's
behaviour-by-test claim maps to a genuine on-chain assert (R3-003). No
coverage finding rose to medium+ — the one functional defect (C001 / R4-001)
is a frontend decode gap, not a test gap.

## Build / dependency / ops notes
No dependency, build, or infra findings rose to medium or above. The closest
ops-adjacent item is the documentation redundancy: deployment IDs are
triple-sourced against the authoritative `frontend/src/config/deployment.json`
(C006 / R2-001) and the CONFIGURING-blocker rationale is restated 4-6 times
(C007 / R2-002). Concrete action items for the follow-up: (1) make
`deployment.json` the single source and replace the inline ID tables in both
e2e markdown files with a pointer; (2) state the blocker/fallback policy once
and cross-reference it. Both are low severity, no action required for this
cycle's pass.

## Methodology
- **4 of 4** configured reviewers realized (dimensions per `## Reviewer Config`:
  correctness=R1, simplicity=R2, security=R3, sui-move-idioms=R4 reported as
  "sdk2-dappkit-idioms"). All four `subagent-*.json` files present and
  well-formed; no dropped dimension, no synthetic dropout cluster needed. All
  four returned `verdict: pass`.
- **Coverage:** findings touch `e2e/results.md`, `e2e/run-lifecycle.md`,
  `frontend/src/lib/competition.ts`, and `frontend/src/components/AdminPanel.tsx`
  (with `sources/pool.move` cited for on-chain confirmation) × 4 realized
  reviewers; 15 reviewer findings total.
- **Clusters before split:** 14 (C001 medium; C002 merges R3-002+R1-003 on
  `AdminPanel.tsx:92`; C009 merges the four C001-fix confirmations on
  `AdminPanel.tsx:145`; remaining singletons). After split: 14 (no
  mega-clusters; no `categories.length >= 3 && agreement >= 3` cluster, so no
  splits needed).
- **Verification:** 1 medium cluster (C001 / R4-001) verified against source —
  opened `competition.ts:55-78`, confirmed the line-64 string branch returns
  the base64 value verbatim, severity re-derived as medium. 0 critical/high
  clusters to verify. 0 false positives caught.

<!--
forge-cluster-summary:
critical=0
high=0
medium=1
low=7
info=6
-->
