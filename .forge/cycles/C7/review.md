# C7 Consolidated Review — AC-004 / AC-005 / AC-006 / AC-012

- **Cycle:** C7
- **Acceptance criteria:** AC-004, AC-005, AC-006, AC-012
- **Deliverable:** Frontend register + bet flows on the SDK 2.0 / `@mysten/dapp-kit-react` stack. Adds the write side on top of C6's read-only view: `pool::register<T>` (exact entry-fee split off `tx.gas`), `betting::place_bet<T>` (match index + selection + Clock), per-match disabled-control rules mirroring the on-chain abort precedence, plus `devInspect`-backed reads (viewer score via `pool::score_of<T>`, existing bets via two-pass `has_bet`/`bet_selection`). Wallet-only signing via `useDAppKit().signAndExecuteTransaction`.
- **Reviewers (4, opus):** correctness, simplicity, security, sdk2-dappkit-idioms.
- **Objective gate:** `cd frontend && pnpm build` exits 0 — **VERIFIED GREEN** (` ✓ Compiled successfully`, ` ✓ Generating static pages (4/4)`), plus `npx tsc --noEmit` exits 0 (strict TS, no `any`/`@ts-ignore`).
- **Selected worker:** worker-3 (two-pass existing-bet read avoids the single-PTB abort-kills-batch hazard; `setSender` on every `devInspect`; score read gated on `registered`; official `SUI_CLOCK_OBJECT_ID`/`normalizeSuiAddress`; on-chain-precedence `betDisabledReason`; live 15s clock tick).

## Verdict

**PASS.** Zero critical and zero high findings across all four dimensions, both pre- and post-remediation. The pre-remediation raw reviewer totals were **critical: 0, high: 0, medium: 3, low: 18** across the four dimensions. After clustering by root cause the actionable findings collapse to **4 clusters** (1 security-medium + 2 simplicity-medium + 1 simplicity-low duplication cluster); the remaining 16 low findings are positive verifications and minor nits accepted as-is. Every cluster was remediated, so the count of *open* clusters at every severity is now **0**. Two table-/transaction-scope items remain deferred per spec (not defects).

The four dimensional reviewers all independently returned **PASS** with zero critical/high; the security reviewer explicitly verified the load-bearing AC-004 invariant (exact `entryFeeMist` split off `tx.gas`, double-guarded by `pool::register`'s `EWrongFee`) against `sources/pool.move`, and the correctness reviewer verified AC-005/006 argument order and selection encoding against `sources/betting.move`.

---

## Findings clustered by root cause

### Cluster A — Exported tx builders not range-validating their BCS inputs  ·  RESOLVED

- **Members:** SEC-3 (security)
- **Dimensions:** security
- **Severity:** medium
- **File/line:** `frontend/src/lib/tx.ts:113`
- **Issue:** `buildPlaceBetTx` forwarded `selection: number` and `matchIdx: number | bigint` straight to `tx.pure.u8(selection)` / `tx.pure.u64(BigInt(matchIdx))` with no bounds check. Every wired call site supplies legal values (the `SELECTION_*` constants 0/1/2 and real competition match indices), and the chain re-asserts `selection <= 2` (`EInvalidSelection`) / `EDrawOnKnockout`, so the worst realistic outcome was a confusing generic "Could not place bet" error from a BCS serializer throw rather than fund loss or signing deception. But the builders are exported, test-load-bearing module functions a future caller could reuse outside the disciplined JSX path. Capped at medium because the chain is the real boundary.
- **Resolution:** Narrowed `buildPlaceBetTx`'s `selection` param from `number` to the exported `Selection` union and added explicit `RangeError` guards (`matchIdx >= 0`; `selection ∈ {0,1,2}`) before BCS encoding, making the exported builder self-protecting for future callers. Legal-value call-site behavior unchanged; `tsc` + `build` green.

### Cluster B — Dead exported `BET_ABORT` constant  ·  RESOLVED

- **Members:** SIM-1 (simplicity)
- **Dimensions:** simplicity
- **Severity:** medium
- **File/line:** `frontend/src/lib/tx.ts:37-45`
- **Issue:** `BET_ABORT` was exported with a full doc comment but read nowhere in `src/` (zero non-definition references). The disabled-control UI keys off the `BetDisabledReason` string union, not these numeric codes, and the same abort codes are already documented in prose. Pure scaffolding that implies a non-existent consumer and invites drift from the real on-chain codes.
- **Resolution:** Deleted the dead `BET_ABORT` export; folded the abort-code list (100-106) into the adjacent prose doc comment so parity documentation is preserved without an unused export.

### Cluster C — gRPC shape-tolerant coercers duplicated across modules  ·  RESOLVED

- **Members:** SIM-2 (simplicity)
- **Dimensions:** simplicity
- **Severity:** medium
- **File/line:** `frontend/src/lib/competition.ts:47-62` (vs. `frontend/src/lib/sui.ts:55-73`)
- **Issue:** `competition.ts` redefined `asBigInt` and `asNumber` with byte-identical bodies to `sui.ts` (the doc comment even said "Mirrors sui.ts's asBigInt"). These coercers exist to absorb the gRPC-vs-JSON-RPC `json`-projection shape quirk inherited from C6's Cluster B fix; two copies mean a future fix to that quirk has to land in two places or silently diverge. The single highest-value dedup in the C7 delta.
- **Resolution:** Extracted `asBigInt`/`asNumber` verbatim into a new `frontend/src/lib/json.ts` and imported them from both `sui.ts` and `competition.ts`; removed both local copies. Shape-tolerant semantics preserved exactly. `asAddress` left in `sui.ts` (its only consumer).

### Cluster D — `RoundStatus` label/type duplicated across view components  ·  RESOLVED

- **Members:** SIM-3 (round-status label map, `MatchList.tsx:59-63` vs `PoolView.tsx:24-29`), SIM-6 (inline `RoundStatus` union re-spelling, `MatchList.tsx:235-249`)
- **Dimensions:** simplicity
- **Severity:** low
- **Issue:** `MatchList.ROUND_STATUS_LABEL` duplicated the `LOCKED`/`OPEN`/`RESOLVED` rows of `PoolView.roundStatusLabel`, and `betDisabledReason`'s `roundStatus` param re-spelled the exported `RoundStatus` union as an inline `'LOCKED' | 'OPEN' | 'RESOLVED'` literal. Both drift if the `RoundStatus` union ever gains/loses a member.
- **Resolution:** Added an exported `roundStatusLabel(status)` helper (backed by a single `ROUND_STATUS_LABEL` record including the `CONFIGURING` row) to `sui.ts`, consumed from both `MatchList` and `PoolView`; deleted both local label maps. Imported `type RoundStatus` from `@/lib/sui` in `MatchList` and typed `betDisabledReason`'s param as `RoundStatus`.

### Accepted / positive verifications (no remediation required)

Sixteen low findings were verified and accepted as-is — they are positive verifications of load-bearing invariants or harmless nits explicitly out of remediation scope:

- **Security positive verifications (6, low):** exact bounded entry-fee split with no wallet-drain vector (`tx.ts:70`); `moveCall` targets/object-IDs/coinType sourced only from trusted `deployment.json` — no target-string injection (`tx.ts:71`); `checksEnabled:false` `devInspect` reads are read-only, BCS-decoded, range-validated, try/catch-guarded, and never feed a signed tx (`tx.ts:145`); `FailedTransaction`-vs-success handled correctly — no "placed" on failure (`RegisterButton.tsx:53`); displayed fee equals signed fee — no fee-display deception (`RegisterButton.tsx:80`); malformed/hostile Competition projection can only mis-render read-side UI, never build a harmful tx (`competition.ts:110`); no secrets/keys/seed handling and no unsafe DOM sinks in the C7 surface (`MatchList.tsx:45`).
- **Correctness positive verifications / minor nits (5, low):** empty-round `windowClosed` inverts on-chain semantics but is unreachable (no `BetForm` row renders for a zero-match round) (`MatchList.tsx:38-46`); 15s clock-tick boundary slack backed by the on-chain `EWindowClosed` guard (`MatchList.tsx:108-111`); partial existing-bets read can leave `hasBet=true`/`selection=null` (disabled control correct, pick not shown) — graceful, never a double-bet (`tx.ts:204-251`); `score_of` returns 0 for non-registered so the gating invariant lives in `PoolView` (`tx.ts:131-158`); selection narrowing to {0,1,2} correctly drops an impossible out-of-range u8 (`tx.ts:246`).
- **Simplicity nits accepted (2, low):** selection labels spelled across `GROUP_OPTIONS`/`KNOCKOUT_OPTIONS`/`SELECTION_LABEL` (`BetForm.tsx:41-65`); `teamNames` exposed on `CompetitionData` but only consumed internally (`competition.ts:32`).
- **SDK 2.0 / dapp-kit idiom positive verifications (2, low):** `openMatchIdxs` `useMemo` yields a fresh array ref but `state` only churns on real load-state transitions — no loop (`MatchList.tsx:113`); optional chaining on a definitely-present `FailedTransaction` error is defensively correct and matches the dapp-kit doc example verbatim (`RegisterButton.tsx:56`).

---

## Deferred per spec (NOT defects)

1. **Round resolution / scoring-write flows** — admin round-result settlement and score mutation are out of the C7 register+bet scope; deferred to C8.
2. **Pot distribution / payout** — winner payout and pot settlement signing flows are deferred to C8.

(Note: the C6-deferred read items — viewer score via `devInspect` of `score_of<T>`, and existing-bet reads — were *delivered* this cycle; only the write-side settlement/payout flows remain deferred.)

---

## What was verified

- **Build + types green.** `cd frontend && pnpm build` exits 0 (` ✓ Compiled successfully in 1323ms`, ` ✓ Generating static pages (4/4)`); `npx tsc --noEmit` exits 0 (strict TS); no `any` / `@ts-ignore` introduced during integration.
- **AC-004 (register) matches source.** `buildRegisterTx` splits EXACTLY `entryFeeMist` off `tx.gas` (`tx.pure.u64`) and calls `pool::register<T>` with `[tx.object(pool), feeCoin]` in the right order; double-guarded by `pool::register`'s `payment.value() == entry_fee` (`EWrongFee`) assert. The gas-coin remainder stays with the signer.
- **AC-005 / AC-006 (bet) match source.** `buildPlaceBetTx` targets `betting::place_bet<T>` with `[pool(&mut), competition(frozen), pure.u64(matchIdx), pure.u8(selection), Clock 0x6]` in the exact on-chain argument order; selection encoding home/draw/away = 0/1/2 matches the `betting::selection_*` sentinels; knockout matches omit Draw (mirrors `EDrawOnKnockout`). Window-close uses `now + 60_000 >= earliestKickoff` additively, mirroring `betting.move:112` (`WINDOW_CLOSE_LEAD_MS`) and avoiding u64 underflow.
- **Disabled-control precedence mirrors aborts.** `betDisabledReason` resolves a single reason in the on-chain abort order: pool-inactive → unregistered → already-bet → round-locked → window-closed (matching `place_bet`'s `ENotRegistered → EAlreadyBet → ERoundLocked → EWindowClosed`).
- **AC-012 reads (devInspect).** `client.core.simulateTransaction({ checksEnabled:false, include:{ commandResults:true } })` with `setSender(normalizeSuiAddress(who))`; BCS-decode `returnValues[0].bcs` via `bcs.U64/U8/Bool`. Two-pass existing-bet read (`has_bet` for all matches, then `bet_selection` only where true) avoids the single-PTB abort-kills-batch hazard. Score read gated on `registered`.
- **SDK 2.0 idioms clean.** Signing via `useDAppKit().signAndExecuteTransaction({ transaction })` with the `FailedTransaction`/`Transaction` discriminated union handled per the dapp-kit doc; no removed `useSignAndExecuteTransaction`/`@tanstack/react-query`/1.x `SuiClient`/`devInspectTransactionBlock`; typed pure builders (`tx.pure.u64(bigint)`/`u8`/`address`), official `SUI_CLOCK_OBJECT_ID`/`normalizeSuiAddress` from `@mysten/sui/utils`; `'use client'` + `ssr:false` dynamic import for the wallet/gRPC shell. Every API call checked against installed `node_modules` `.d.mts`.
- **No new fund-loss / signing-deception / XSS / key-handling surface.** Wallet-only signing; no `dangerouslySetInnerHTML`/`eval`/`innerHTML`/untrusted URL; no key/seed/mnemonic material; all `moveCall` targets/object-IDs/coinType from bundled `deployment.json`.

---

## Machine-readable cluster summary

```cluster-summary
critical: 0
high: 0
medium: 0
low: 0
resolved: 4
accepted: 16
deferred: 2
status: pass
```
