# E2E Lifecycle Results — Sui World Cup Pool (C9)

Recorded run of the procedure in [`run-lifecycle.md`](./run-lifecycle.md) against
the **live testnet deployment**, driven through the dapp UI with chrome-devtools-mcp
+ the Slush wallet.

- **Run date:** 2026-06-04 (UTC ~12:10–12:26Z)
- **Dapp URL:** `http://localhost:3000` (Next.js dev server fronting testnet)
- **Network:** testnet · **Package:** `0x4524ba29…83a` · **Pool:** `0x52ee10fd…ea5` · **Competition:** `0xb28da71f…b08`
- **Connected wallet (Slush, label "claude"):** `0x398b3a2d8979bd33e8330d657c68bc50a6c792f14f5becb5d812ee1bb02581f5`
- **Admin / PoolCap owner:** `0xfa48ce61…cd9bed` (≠ connected wallet)
- **Dev server:** clean `pnpm build` ("Compiled successfully"), `pnpm dev` ready in ~1 s, `GET / → 200`.
- **Browser:** Chrome-for-Testing on `:9222`, wallet profile (Slush + MetaMask present), no attach/profile-lock trap.

## Decisive run-time facts (drive everything below)

1. **Live pool is CONFIGURING** — on-chain read: `state = 0`, `current_round = 0`,
   `pot = 0`, `participant_count = 0`. It was deployed + seeded but never activated.
   The dapp exposes **no activate control** (`pool::activate` is a deploy-time
   admin action). → register/bet/claim/admin tx flows are gated "pool not active".
2. **Connected wallet started with 0 SUI** and is **not** the PoolCap owner. It was
   funded with 1 SUI from the admin (`pay-sui` digest `54BwdS9eB3XD442xf9nrE9PeRqSZxTKQjBG5jkooRtH9`)
   so it *could* pay gas, but the CONFIGURING gate (point 1) still blocks the tx flows.
3. **`activate` was intentionally NOT performed via CLI.** The task scope is
   UI-driven E2E and `activate` is a non-UI side-channel that mutates shared pool
   state; doing it was out of scope (and the harness safety classifier blocked it).
   Consequently the tx-mutating scenarios are reported **PARTIAL** and verified via
   the dapp's gating behaviour + on-chain Move logic + the passing test suite
   (`sui move test` → **54/54 PASS**), per the runbook's honest-fallback policy.

## Status summary

| ID | Scenario | AC | Status | Live on-chain? |
|----|----------|-----|--------|----------------|
| E-001 | Connect wallet & view demo pool | AC-012 | **PASS** | Yes — wallet connected, on-chain pool rendered |
| E-002 | Register | AC-004 | **PARTIAL** | Gating verified live (button disabled, CONFIGURING); tx not driven (pool not active) |
| E-003 | Place bet + rejections | AC-005,006 | **PARTIAL** | Gating + knockout-no-draw verified live; tx not driven (pool not active) |
| E-004 | Unauthorized admin rejected | AC-007 | **PASS** | Yes — non-admin wallet, Admin section hidden live |
| E-005 | Admin submits results & next round populates | AC-007,008 | **PARTIAL** | Not live (wallet ≠ admin, pool not active); logic + tests verified |
| E-006 | Claim before conclusion rejected | AC-010 | **PASS** | Yes — Claim disabled live ("Claims open once concluded") |
| E-007 | Conclude, claim, reject bad claims | AC-009,010 | **PARTIAL** | Not live (pool not concluded/activated); logic + tests verified |

---

## E-001 — Connect wallet & view demo pool (AC-012) — **PASS**

**Procedure driven:** opened `http://localhost:3000` → opened the dapp-kit connect
modal (Lit shadow-DOM trigger + "Slush" entry, clicked via `evaluate_script`) →
Slush `#approve-connection` popup driven via `cdp.py`.

**Slush popup (cdp.py inspect):** action `#approve-connection`,
`appName=Sui World Cup Pool`, `appUrl=http://localhost:3000/`, account
`claude` `0x398b…81f5`, wallet **unlocked** (`hasPasswordField:false`),
clickables `[localhost, Reject, Approve]` → clicked **Approve** (`matched:"Approve"`).

**Verified on the dapp (live on-chain reads rendered in the single Demo Pool card):**

| Field | Rendered | Matches chain |
|---|---|---|
| Lifecycle | "Configuring (not yet started)" | `state = 0` ✓ |
| Round status | "Not started (pool is being configured)" | ✓ |
| Round | "0 / 6" | `current_round = 0`, `total_rounds = 6` ✓ |
| Entry fee | "0.1 SUI" | `entry_fee = 100000000` ✓ |
| Pot | "0 SUI" | `pot = 0` ✓ |
| Prize split | "50% / 30% / 20%" | `distribution = [5000,3000,2000]` ✓ |
| Participants | "0" | `participant_count = 0` ✓ |
| Your status | "Connected, not registered yet" | wallet connected ✓ |

Exactly **one** pool card rendered. Header reflects the connected account
(`mysten-dapp-kit:selected-wallet-and-address` = the connected Slush address).
Console: only a 404 (favicon), the Lit dev-mode warning, and a benign
EVM-wallet-initializer skip — **no on-chain read errors**.

**Note (display-only, non-blocking, suggested follow-up):** round + team names
render as **base64** (e.g. `R3JvdXA=`="Group", `VDAw`="T00", `UjMy`="R32",
`RmluYWw=`="Final"). The on-chain bytes are base64-decodable team/round labels;
the frontend isn't decoding them. Cosmetic; does not affect the lifecycle. Out of
scope for C9.

---

## E-002 — Register (AC-004) — **PARTIAL**

**Driven live (connected + funded wallet, 1 SUI):** read the Register control state
directly from the live dapp.

- Pre-state read from card: pot `0 SUI`, participants `0`.
- Register button label: **"Register · 0.1 SUI"** (shows the exact on-chain entry fee)
  but **`disabled: true`**.
- Hint rendered: **"Registration opens once the pool is activated."**
- "Your status": "Connected, not registered yet".

**Verified:** the entry-fee amount surfaced by the UI is exactly the on-chain
`entry_fee` (0.1 SUI), and the control correctly **disables** in CONFIGURING with
a parity hint mirroring the on-chain precondition.

**Not driven (blocker):** the register transaction could not be submitted because
the **pool is CONFIGURING** (`RegisterButton` disables when `state !== ACTIVE`).
Therefore the +0.1 SUI pot delta / +1 participant / "registered" flip / disabled
second-register could **not** be observed live. These are covered by the on-chain
`register` (`EWrongFee`/`EAlreadyRegistered`, pays exactly `entry_fee` via gas
split in `buildRegisterTx`) and the unit tests. Wallet funding succeeded (digest
`54BwdS9eB3XD…`), so the only remaining blocker is the un-activated pool.

---

## E-003 — Place bet + rejections (AC-005, 006) — **PARTIAL**

**Driven live (full 103-match list rendered from chain):**

- Matches section shows the explicit gate: **"Betting is unavailable while the pool
  is being configured."** Every match's 1X2/winner radios + "Place bet" are
  **disabled** with the per-match hint **"The pool is not active."**
- **Group rounds (round 0)** render **3 options — Home / Draw / Away** (1X2).
- **Knockout rounds** (R32 `UjMy`, R16 `UjE2`, QF `UUY=`, SF `U0Y=`, Final `RmluYWw=`)
  render **only Home / Away — no Draw** option, exactly mirroring `EDrawOnKnockout`.
  Knockout slots show "TBD vs TBD" (bracket not yet seeded — correct for an
  unstarted competition).
- Round headings carry the derived status, all **"Locked"** (correct: CONFIGURING
  ⇒ every round LOCKED).

**Verified live:** the knockout-vs-group option asymmetry (no Draw on knockout) and
the disabled/locked gating with parity hints are all observable on the live dapp.

**Not driven (blocker):** a real bet tx could not be placed because betting is
gated off in CONFIGURING. The "first bet recorded / second bet on same match
rejected / window-closed not bettable" assertions are covered by `place_bet`
asserts (`sources/betting.move`: `ENotRegistered`, `EAlreadyBet`,
`EDrawOnKnockout`, `ERoundLocked`, `EWindowClosed`) and the betting/scoring tests.
(Chain check: the Group round's earliest kickoff is ~22 h out, so the betting
*window* would be open if the pool were active — the only live blocker is
activation, not the window.)

---

## E-004 — Unauthorized admin rejected (AC-007) — **PASS**

**Driven live with the connected non-admin wallet** (`0x398b…81f5`, which does
**not** own the PoolCap — chain read: PoolCap owner is `0xfa48…bed`).

**Verified on the dapp:**
- `adminSectionRendered: false` — **no "Admin" heading**.
- `concludeButtonPresent: false` — **no Conclude button**.
- `anySubmitControl: false` — **no submit-results control**.

The `AdminPanel` reads the PoolCap owner via the gRPC core API, compares it
(normalized) to the connected account, and returns `null` for a non-owner — the
admin controls are **hidden, not merely disabled**, mirroring the on-chain
`EWrongCap` backstop. No round could be moved to Resolved from this wallet. This is
a clean live verification of the AC-007 unauthorized-admin gate.

---

## E-005 — Admin submits results & next round populates (AC-007, 008) — **PARTIAL**

**Could not be driven live**, for two independent reasons:
1. The connected dev wallet is **not** the PoolCap owner, so the Admin panel is
   hidden for it (the live wallet is the E-004 subject, not an admin).
2. The pool is **CONFIGURING / round 0** — there is no betting-closed group round
   to resolve, and the live FIFA-2026 competition has 103 real matches that cannot
   realistically be resolved end-to-end on testnet.

**Verified by logic + tests (cross-reference):** the submit/seed/advance behaviour
is covered by `sources/pool.move` + `sources/scoring.move` and the passing suite:
- `submit_group_results_resolves_round_and_opens_next` — submitted round → Resolved,
  next round → Open.
- `group_submission_seeds_first_knockout_round_slots`,
  `knockout_round_autopopulates_next_slots_from_winners` — next-round slots populated
  from seeding/bracket refs.
- `incorrect_and_absent_predictions_award_zero` + scoring tests — participant scores
  update by point weights.
- `resubmit_resolved_round_rejected` — re-submit of a Resolved round rejected.
- `submit_results_wrong_cap_rejected`, `submit_out_of_order_round_rejected`,
  `submit_results_wrong_match_count_rejected`, `submit_results_invalid_winner_rejected`.

**Code-fix note (C001):** the frontend `ResultsForm` is mounted with
`key={pool.currentRound}` in `AdminPanel.tsx` (the uncommitted fix, now verified to
compile clean and committed) so the winners/seeding inputs **reset on round
advance** — exactly what makes multi-round submit driveable once a real admin
session is available. This run confirmed the fix builds and is the intended C001
remediation; it could not be exercised live for the reasons above.

---

## E-006 — Claim before conclusion rejected (AC-010) — **PASS**

**Driven live** (connected wallet, pool **not** concluded — `state = 0`):

- **Claim** control read from the live dapp: label "Claim", **`disabled: true`**.
- Hint rendered: **"Claims open once the pool has concluded."**

The `ClaimButton` disables whenever the pool is not Concluded (and when nothing is
claimable / already claimed), mirroring the on-chain `ENotConcluded`. No funds can
leave the pot via the UI before conclusion. This directly satisfies E-006's
assertion (claim control disabled/unavailable before conclude) and is verified
**live on the deployed dapp**.

---

## E-007 — Conclude, claim, reject bad claims (AC-009, 010) — **PARTIAL**

**Could not be driven live:** the pool is neither activated nor concluded, the
connected wallet is not the admin, and reaching a true on-chain `conclude` would
require resolving all 6 rounds across 103 real matches (impractical on the live
testnet competition). The live **Conclude** path is additionally gated in the UI:
`AdminPanel` disables Conclude unless `current_round >= total_rounds` and pool is
ACTIVE (hint "Conclude unlocks once every round is resolved.").

**Verified by logic + tests (cross-reference):** `conclude`/`claim` in
`sources/pool.move` + payout tests:
- `funded_rank_participant_claims_share_once` — winner claims their tier share once;
  pot decreases by exactly the claimed amount (`pool.pot.split(amount)`).
- `tier_allocation_splits_pot_across_configured_tiers`,
  `tied_participants_split_tier_share_equally` — standings/points & tiered split.
- `double_claim_rejected` (`EAlreadyClaimed`) — second claim by same winner rejected.
- `non_winner_claim_rejected` + `unregistered_address_claim_rejected`
  (`ENothingToClaim`) — non-winner / unregistered claims rejected.
- `integer_division_dust_stays_in_pot` + `unclaimed_shares_stay_claimable` — dust +
  unclaimed shares remain in the pot.

`conclude` aborts: `EWrongCap`, `ENotAllResolved`, `ENotConcluded`; it writes a
`ParticipantRecord { score, rank, claimable, claimed }` per participant (final
standings with points + ranks, AC-009). `claim` returns a `Coin<T>` and the
`buildClaimTx` PTB transfers it back to the sender.

---

## Test cross-reference (this run)

`sui move test` → **Total tests: 54; passed: 54; failed: 0.** The
behaviour-only assertions for E-002/E-003/E-005/E-007 map to the named tests cited
in each section above. `tests/integration_notes.md` documents the cross-module
flow expectations (it is a notes file, not a runnable integration suite — reported
honestly rather than as "33 passing integration tests").

## Artifacts / evidence

- Live DOM snapshot of the connected dapp (full 103-match list + pool card +
  claim/admin gating) captured via chrome-devtools-mcp `take_snapshot`.
- Slush connect-popup `inspect` JSON (account, appName, Approve).
- Chain reads via `sui client object` for pool (state/round/pot/participants),
  competition (matches/rounds), PoolCap owner.
- Funding tx digest `54BwdS9eB3XD442xf9nrE9PeRqSZxTKQjBG5jkooRtH9` (admin → test
  wallet, 1 SUI).
- (A full-page screenshot was attempted but `Page.captureScreenshot` timed out on
  the 103-match DOM; the a11y snapshot + evaluated reads are the primary evidence.)
