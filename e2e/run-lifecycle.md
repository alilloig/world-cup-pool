# E2E Lifecycle Runbook — Sui World Cup Pool (C9)

Reproducible procedure for driving the **deployed testnet dapp** through scenarios
**E-001..E-007** with real browser automation + the Slush wallet. This is the
runbook (how to reproduce); the recorded run with statuses is in
[`results.md`](./results.md).

> **Prime directive: faithful reporting.** Where a step cannot be driven on the
> live deployment, the recorded run says so honestly (PARTIAL/BLOCKED with the
> exact reason) and falls back to verifying the *behaviour* via the dapp's gating
> + the on-chain Move logic + the passing test suite. Do not invent a PASS.

---

## 1. Deployed testnet context

All IDs are read from `frontend/src/config/deployment.json` (verified against
chain on the run date).

| Thing | Value |
|---|---|
| Network | `testnet` |
| Package | `0x4524ba294efec1f9be04a49f6b5452e999e01ce3340c9830da85809c7c09483a` |
| Pool (shared) | `0x52ee10fdb3250f7921c91030bd9c8615c45636b4d0c9b78f1d1213f039cc7ea5` — `Pool<0x2::sui::SUI>` |
| Competition (shared) | `0xb28da71f452dd73b9bbb2799cef050800dda93574ab806bc133e3ab31d841b08` — FIFA-2026, 48 teams, 12 groups, rounds Group/R32/R16/QF/SF/Final, 103 matches |
| PoolCap (admin) | `0x4263d9aeb8cbd1d4419e51373fae69725ded23096f578e7defba0985c0c97858` — owned by `0xfa48ce61…cd9bed` |
| BookieCap | `0x0b0dccde717584a7d3be491a51739dea552049d03ab965fc670bf06589bf1758` |
| Publisher / admin / deployer | `0xfa48ce61314393474915fa05cb757810a6b8aab1c3c11b4b1d265b4cdccd9bed` |
| Entry fee | `100000000` mist = `0.1 SUI` |
| Prize split | `[5000, 3000, 2000]` bps = 50% / 30% / 20% |
| Publish tx | `3HUPBUJJvTqTiBnif6mqXRY3CFHNgNfJSFZKGpbKqGaS` |

**Live pool state on the run date (critical for reproducibility):** `state = 0`
(CONFIGURING), `current_round = 0`, `pot = 0`, `participant_count = 0`. The pool
was deployed + seeded but **never activated**, and the dapp UI exposes **no
activate control** (`pool::activate` is a deploy-time admin action). This gates
all participant/admin tx flows behind "pool not active" — see the blockers in §6.

---

## 2. Prerequisites

- **Node + pnpm**, repo at `/Users/alilloig/workspace/sui-world-cup-pool`.
- **Sui CLI** ≥ 1.69 on `testnet` env (`sui client active-env` → `testnet`); used
  only for read-only chain inspection and (optionally) funding a test wallet.
- **Google Chrome for Testing** with the persistent dev profile at `~/dev-chrome`,
  where **Slush is installed and unlocked**.
- **chrome-devtools-mcp** configured to *attach* to `http://127.0.0.1:9222`
  (`--browser-url`, injected by the SessionStart patch hook).
- A **funded testnet wallet** in Slush to drive any transaction (register / bet /
  conclude / claim each cost gas; register additionally needs ≥ 0.1 SUI).

---

## 3. Tooling used (exact)

| Layer | Tool | Role |
|---|---|---|
| Browser bring-up | **`launch-dev-chrome`** skill | Launch Chrome-for-Testing on `:9222` with the wallet profile; verify no profile-lock / attach trap. |
| Dapp driving | **chrome-devtools-mcp** (`new_page`, `take_snapshot`, `evaluate_script`, `list_console_messages`) | Navigate, read the a11y tree / DOM, click. The dapp-kit `ConnectButton` is a Lit web component — its trigger + the "Slush" entry live in a **shadow root**, so clicks are dispatched via `evaluate_script` walking `shadowRoot` (a plain `click` on the host times out on interactivity). |
| Wallet popups | **`drive-slush-wallet`** skill (`scripts/cdp.py`) | chrome-devtools-mcp cannot see `chrome-extension://` popups; `cdp.py targets / inspect / click` drives the Slush Approve/Sign/Confirm popups over raw CDP. |
| Chain reads | **Sui CLI** (`sui client object/gas`) | Verify on-chain pool/competition/cap state and tx digests independent of the UI. |

Dapp URL (local dev server fronting the **testnet** deployment): `http://localhost:3000`.

---

## 4. Environment setup

```bash
cd /Users/alilloig/workspace/sui-world-cup-pool/frontend

# 1. (once) install deps if node_modules is missing
pnpm install

# 2. confirm a clean build (the C001 fix `key={pool.currentRound}` compiles)
pnpm build            # → "Compiled successfully"

# 3. start the dev server in the background
nohup pnpm dev > /tmp/swcp-dev.log 2>&1 &
# wait for ready
until curl -s -o /dev/null -w '%{http_code}' http://localhost:3000 | grep -q 200; do sleep 1; done
```

Bring up the wallet browser (run the **launch-dev-chrome** skill, or directly):

```bash
pkill -f "Google Chrome for Testing" 2>/dev/null; sleep 1
"/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing" \
  --remote-debugging-port=9222 --user-data-dir="$HOME/dev-chrome" >/dev/null 2>&1 &
sleep 3
curl -s http://127.0.0.1:9222/json | \
  grep -oE 'chrome-extension://opcgpfmipidbgpenhmajoajpbobppdil' | sort -u  # Slush present
```

Then attach chrome-devtools-mcp and open the dapp: `new_page http://localhost:3000`.

### (Optional) make the participant flows live-drivable

The live pool is **CONFIGURING**, which disables register/bet/claim. To drive
E-002/E-003 as real on-chain transactions you must, as a one-time setup
**outside the dapp UI** (the UI has no control for these):

1. **Fund the wallet** if it has 0 SUI (testnet faucet, or transfer from a funded
   address). The wallet needs ≥ ~1 SUI (gas + the 0.1 entry fee).
2. **Activate the pool** with the admin's PoolCap:
   ```bash
   sui client call --package <PKG> --module pool --function activate \
     --type-args 0x2::sui::SUI \
     --args <POOL_ID> <POOL_CAP> 0x6 --gas-budget 20000000
   ```
   `activate` succeeds because the distribution `[5000,3000,2000]` is non-empty
   and sums to 10000 (`ENoDistribution` not hit). It sets `state = ACTIVE`,
   `current_round = 0`.

> On the recorded C9 run, funding succeeded but **the `activate` side-channel was
> intentionally not performed** — the task scope is UI-driven E2E and `activate`
> is not a dapp control. The downstream tx scenarios are therefore reported as
> PARTIAL/blocked-by-CONFIGURING and verified via gating + Move logic + tests.
> A maintainer who wants a full live drive runs the two steps above first.

---

## 5. Per-scenario procedure (E-001..E-007)

For each scenario: drive the dapp via chrome-devtools-mcp; whenever a Slush popup
opens, switch to `cdp.py` (discover → inspect → click) then verify back on the
dapp. The Slush extension id is `opcgpfmipidbgpenhmajoajpbobppdil`.

### E-001 — Connect wallet & view demo pool (AC-012)
1. `new_page http://localhost:3000`; `take_snapshot`.
2. Open the connect modal: `evaluate_script` to find
   `mysten-dapp-kit-connect-button`, walk its `shadowRoot`, click the trigger
   button, then click the **"Slush"** entry.
3. Drive the connect popup:
   `python3 scripts/cdp.py targets opcgpfmipidbgpenhmajoajpbobppdil` →
   `inspect <id>` (expect `#approve-connection`, `appName=Sui World Cup Pool`) →
   `click <id> "Approve"`.
4. Verify the **single** "Demo Pool" card renders on-chain values: entry fee,
   pot, prize split, lifecycle + round status, participant count; header shows the
   connected address.

### E-002 — Register (AC-004)
1. Read the pot + participant count from the card.
2. Click **Register · 0.1 SUI** → drive the Slush `#approve-transaction` popup
   (`inspect` → `click … "Approve"`).
3. Verify: pot **+ exactly 0.1 SUI**, participant count **+1**, "Your status"
   flips to "Registered in this pool.", and the button becomes **Registered**
   (disabled). Attempt a second Register from the same address → button is
   disabled ("You are already registered in this pool.") / tx aborts
   `EAlreadyRegistered`.

### E-003 — Place bet + rejections (AC-005, 006)
1. With round-0 (Group) window open (> 60 s before earliest kickoff), pick a 1X2
   option on a Group match → **Place bet** → approve the Slush tx.
2. Verify the pick renders read-only ("Your pick: …"); a second bet on the same
   match is rejected (control shows "You have already bet on this match." /
   `EAlreadyBet`).
3. Confirm a **knockout** match (R32+) offers **only Home/Away** (no Draw —
   `EDrawOnKnockout`), and a non-open / window-closed round is not bettable.

### E-004 — Unauthorized admin rejected (AC-007)
1. Connect a wallet that does **not** own the PoolCap (`0xfa48…bed`).
2. Verify the **Admin** section, **Conclude** button, and any **Submit-results**
   control are **absent** (the `AdminPanel` returns `null` for a non-owner — hidden,
   not just disabled). On-chain `submit_*` / `conclude` would abort `EWrongCap`.
3. Confirm no round transitions to Resolved.

### E-005 — Admin submits results & next round populates (AC-007, 008)
1. As the **PoolCap holder**, with the group round's betting closed, open the
   Admin view → the **Results form** (mounted with `key={pool.currentRound}` so
   winners/seeding inputs reset per round — the C001 fix).
2. Enter group results + the resolved R32 ordered seeding → **Submit** → approve.
3. Verify: submitted round → Resolved; next round → Open with slots populated from
   the seeding/bracket refs; participant scores update by point weights; a
   re-submit of a Resolved round is rejected (`resubmit_resolved_round_rejected`).

### E-006 — Claim before conclusion rejected (AC-010)
1. While the pool is **not** Concluded, as a registered participant: the **Claim**
   control is disabled/unavailable ("Claims open once the pool has concluded.").
2. Confirm a claim cannot leave the pot before conclusion (on-chain
   `ENotConcluded`).

### E-007 — Conclude, claim, reject bad claims (AC-009, 010)
1. With all rounds resolved (`current_round >= total_rounds`) and pool ACTIVE, as
   admin click **Conclude** → approve. Verify final standings render with points +
   ranks; pool → Concluded.
2. As a winner, click **Claim · <share> SUI** → approve → receive the tier share
   as a `Coin<T>`; pot decreases by **exactly** that amount.
3. Verify: a second claim from the same winner is rejected (`EAlreadyClaimed`); a
   non-winner / unregistered claim is rejected (`ENothingToClaim`); integer-division
   dust + unclaimed shares remain in the pot.

---

## 6. Realistic blockers (and the honest fallback)

- **Pool is CONFIGURING (not activated)** → register/bet/claim/admin tx flows are
  gated in the UI ("pool not active" / hidden admin). The UI has no activate
  control, so a full *UI-only* live drive of E-002/E-003/E-005/E-007 is not
  possible without the out-of-band `activate` in §4. Fallback: verify the dapp's
  **gating behaviour** (disabled controls + exact hints, hidden admin) + the
  on-chain Move aborts + the passing test suite.
- **Test wallet unfunded** → cannot pay gas for any tx. Fund first (faucet /
  transfer). If it can't be funded, every tx scenario is blocked for that reason.
- **Wallet ≠ admin** → the connected dev wallet does not own the PoolCap, so it is
  the correct subject for E-004 but **cannot** drive E-005/E-007 admin actions.
- **103 real FIFA-2026 matches** → genuinely resolving every round to reach a true
  on-chain `conclude` is impractical on the live competition; E-005/E-007 are
  verified by behaviour + logic + tests rather than a full live conclude.
- **Faucet rate-limiting** → the public testnet faucet may 429; retry with
  backoff or fund from another address.

## 7. Cross-reference: on-chain logic + tests

The behaviour-only assertions are backed by `sources/` + the test suite
(`sui move test` → **54/54 pass**). Key aborts: `place_bet`
(`ENotRegistered`/`EAlreadyBet`/`EDrawOnKnockout`/`ERoundLocked`/`EWindowClosed`,
`sources/betting.move`), `submit_group_results`/`submit_knockout_results`
(`EWrongCap`/resubmit/seeding, `sources/pool.move` + `scoring.move`), `conclude`
(`EWrongCap`/`ENotAllResolved`/`ENotConcluded`) and `claim`
(`ENotConcluded`/`ENothingToClaim`/`EAlreadyClaimed`, dust stays in pot).
`tests/integration_notes.md` documents the cross-module flow expectations.
