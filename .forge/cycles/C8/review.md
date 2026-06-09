# Cycle C8 — consolidated review

## Executive summary
The C8 admin-flows frontend (AdminPanel, ResultsForm, ClaimButton, tx.ts)
builds clean and the PoolCap gate plus on-chain aborts keep funds safe, but
the cycle ran with **reduced coverage**: the `correctness` reviewer
(subagent-1) produced no output, so the round-state-machine / write-once /
claim-once acceptance criteria (AC-007/009/010) were never independently
checked this cycle. One confirmed `high` functional bug stands: ResultsForm's
`winners`/`seeding` state never resets when the round advances, so every
multi-round submit after the first builds a mis-sized winner vector until the
admin reloads the page. No critical clusters — the cycle can pass the
zero-critical gate, but the high bug and the dropout should be addressed.

## Cluster summary
- critical: 0
- high: 2
- medium: 0
- low: 4
- info: 2

## Critical findings
(none)

## High findings

### C001 — ResultsForm winners/seeding state never resets when the round advances
- **Location:** `frontend/src/components/ResultsForm.tsx:67-117` (state init
  80-87; consumers 98-99, 122-151) and the mount site
  `frontend/src/components/AdminPanel.tsx:145`.
- **Categories:** sui-move-idioms (dapp-kit React idioms) · **Source id:** R4-001
- **Agreement:** 1 reviewer · **Confidence:** high · **Verification:** confirmed.
- **Evidence (verbatim):**
  > `const [winners, setWinners] = useState<(number | null)[]>(() =>\n    matches.map(() => null),\n  );`
- **Description:** `winners` and `seeding` use lazy `useState` initializers
  derived from the current round's `matches` and `nextRoundMatchCount`. Lazy
  initializers run ONLY on first mount. `AdminPanel` mounts `ResultsForm` with
  no `key` tied to the round (verified at `AdminPanel.tsx:145` — the JSX passes
  `pool`/`competition`/`onSubmitted` only), and `ResultsForm` has no
  `useEffect` resetting the arrays on `pool.currentRound` change. After a
  successful submit, `onSubmitted -> onChanged -> loadPool` refreshes pool
  state and `currentRound` increments; `matches` recomputes via `useMemo`
  (`ResultsForm.tsx:67-70`) to the new round's length while `winners` keeps the
  prior round's length and stale picks. `checked={winners[i] === ...}`
  (lines 200/211/223) and `allWinnersChosen = winners.every(...)` (line 99)
  then operate on a misaligned array.
- **Impact:** After round 0 is submitted, the round-1 form shows stale,
  wrongly-sized winner state: extra matches have no selectable value,
  `allWinnersChosen` can be spuriously satisfied or blocked, and the submitted
  `winnerBytes` vector (line 122) can carry the wrong length/values, which the
  chain rejects with `EBadResults`. The admin must reload the page between
  every round. The e2e admin flow E-005 ("observe the next round") will hit
  this.
- **Verification note:** Read both files at the cited ranges. Confirmed: no
  `key={roundIdx}` at the mount site and no resetting effect; the `useMemo`
  recompute vs. frozen-on-mount `useState` mismatch is real and triggers on the
  exact post-submit refresh path the cycle ships. Severity re-derived as
  **high** (bug the admin hits in normal multi-round use), not critical — no
  funds at risk, the on-chain `EBadResults` assert rejects the malformed tx, and
  a page reload recovers.
- **Recommendation:** Give `ResultsForm` a `key={roundIdx}` at the
  `AdminPanel.tsx:145` mount site (cleanest full-reset idiom), or add a
  `useEffect([roundIdx, matches.length, nextRoundMatchCount])` that
  re-initializes both arrays.

### C009 — Reviewer dropout — process-incomplete coverage
- **Location:** (process finding — no source line) · **Category:** tests-vs-impl
- **Agreement:** n/a (consolidator-emitted) · **Verification:** filesystem.
- **Description:** The dispatch prompt stated a realized reviewer count of 4
  with all configured reviewers producing output, but only three
  `subagent-*.json` files exist on disk: `subagent-2.json` (simplicity),
  `subagent-3.json` (security), and `subagent-4.json` (sui-move-idioms).
  `subagent-1.json` — by the `## Reviewer Config` dimension order
  (correctness, simplicity, security, sui-move-idioms) the **correctness**
  reviewer — is missing. Re-read once after a possible partial write; still
  absent. The cycle therefore ran with **3 of 4** dimensions, and the dropped
  lens is the one that owns this cycle's core acceptance criteria
  (AC-007 write-once result submission, AC-009 conclude/allocation, AC-010
  claim-once) per the Reviewer Prompt's correctness bullet.
- **Impact:** Reduced coverage. No correctness reviewer verified the round
  state-machine gating, the group-vs-knockout submission branch, the seeding
  vector construction, or the claim eligibility logic against the acceptance
  criteria this cycle. This finding is informational under the cycle child's
  pass rule (high findings indicate `fail` only when `critical > 0`, and
  `critical == 0` here), but it means the zero-critical pass rests on
  three lenses, not four.
- **Recommendation:** Re-dispatch the correctness reviewer for C8 (or accept
  the gap explicitly) before relying on this cycle's pass for AC-007/009/010.

## Medium findings
(none)

## Low / info findings
- **C002 (low, security · R3-001)** — `AdminPanel.tsx:83-92,136-145` admin panel
  fails *open*: when the PoolCap-owner read rejects or the cap is not
  `AddressOwner`, `isOwner` is set to `null` and the ResultsForm + Conclude
  controls render to any connected account with only a textual caveat; only a
  definitive `false` hides them (`if (!account || isOwner === false) return null;`,
  line 92). On-chain `EWrongCap` (`sources/pool.move:411,464,504`) rejects the
  actual tx so no funds/state are at risk — this is a misleading UI + weakened
  defense-in-depth, not an exploit. Recommendation: fail closed (hide/disable on
  null read).
- **C003 (low, simplicity · R2-001)** — `ResultsForm.tsx:26-29` re-declares local
  `WINNER_HOME/DRAW/AWAY = 0/1/2` that duplicate the `SELECTION_HOME/DRAW/AWAY`
  already exported by `tx.ts` for the identical on-chain 0/1/2 vocabulary
  (`const WINNER_HOME = 0; ...`). Two hand-synced constant sets for one encoding.
  Import the shared constant.
- **C004 (low, simplicity · R2-002)** — `tx.ts:176` `NO_TEAM_SENTINEL =
  18446744073709551615n` vs. `competition.ts` `NO_TEAM = 0xffffffffffffffffn`:
  the same `u64::MAX` sentinel written in two bases in two modules, neither
  importing the other. Define once and import.
- **C005 (low, sui-move-idioms · R4-002)** — `AdminPanel.tsx:117-126` refreshes
  via fullnode re-read (`onChanged()`) immediately after
  `signAndExecuteTransaction` resolves rather than threading the returned
  `result.Transaction.effects` or awaiting the digest, so the refreshed view can
  momentarily render pre-tx state. Pre-existing C6/C7 pattern; fix once at the
  refresh layer.
- **C006 (info, sui-move-idioms · R4-003)** — `ClaimButton.tsx:47-69` the
  claim-eligibility effect depends on the whole `pool` object
  (`}, [client, account, concluded, pool]);`), which PoolView re-creates each
  refresh, firing redundant `simulateTransaction` round-trips. No correctness
  impact; depend on `[client, account, concluded]` instead. (Re-classified
  low->info: reviewer-rated low but the description states "no correctness
  impact" and the action is a pure perf nicety.)
- **C007 (info, simplicity · R2-003)** — `ResultsForm.tsx:90-101` recomputes the
  `poolActive` / `allResolved` lifecycle predicates that `AdminPanel` also derives
  (lines 94-95); reviewer-rated info. Lift `poolIsActive`/`allRoundsResolved`
  into `@/lib/sui`.
- **C008 (info, security · R3-002)** — `ClaimButton.tsx:71-80,128-141` claim
  gating treats a `null` read-failure as `claimableMist = 0n` and disables the
  button — correctly fail-*closed*; the claim PTB transfers only to the connected
  sender so a tampered/stale UI cannot redirect funds or double-claim. Reviewer
  recorded as observation, no action. Optionally distinguish a null read-failure
  from a genuine zero share in the UI.

## Test & coverage notes
No test evidence files exist for this cycle (`cycles/C8/tests.json`,
`red.log`, `green.log` are all absent), consistent with a `pnpm build`-gated
frontend cycle whose acceptance is build-clean plus e2e ownership deferred to
C9. The material coverage gap is the **dropped correctness reviewer** (C009,
source-of-record R4-001 aside): AC-007/AC-009/AC-010's UI logic — the group
vs. knockout submission branch, the seeding-vector construction, and claim
eligibility — went un-reviewed by its authoritative lens this cycle. C001
(R4-001) is the one functional defect the surviving reviewers caught in that
territory.

## Build / dependency / ops notes
No dependency, build, or infra findings rose to medium or above. The dapp-kit
post-tx refresh pattern (C005 / R4-002) is the closest ops-adjacent item: it is
a known C6/C7 pattern best fixed once at the PoolView refresh layer by threading
returned tx effects or awaiting the digest before refetching — low severity, no
action required for this cycle's pass.

## Methodology
- **3 of 4** configured reviewers realized (dimensions per `## Reviewer Config`:
  correctness, simplicity, security, sui-move-idioms). The dispatch prompt
  asserted 4 realized / all produced output, but `subagent-1.json`
  (**correctness**) is absent on disk after a re-read — the realized count this
  consolidator observed is 3 (simplicity=R2, security=R3, sui-move-idioms=R4).
  The dropout is surfaced as cluster C009.
- **Coverage:** 3 source files touched by findings
  (`ResultsForm.tsx`, `AdminPanel.tsx`, `ClaimButton.tsx`; `tx.ts`/`competition.ts`
  cited for the duplicated sentinels) × 3 realized reviewers; 8 reviewer findings
  total.
- **Clusters before split:** 8 (one per finding; no overlapping
  `(file, line_range)` pairs to merge) + 1 synthetic dropout cluster = 9.
  After split: 9 (no mega-clusters; no splits needed).
- **Verification:** 1 high cluster (C001 / R4-001) verified against source —
  confirmed and re-derived as high. 0 false positives caught. C002/C008 (security)
  and C006 were read in context to confirm the reviewers' own "no funds at risk" /
  "no correctness impact" framing; C006 re-classified low->info accordingly.
