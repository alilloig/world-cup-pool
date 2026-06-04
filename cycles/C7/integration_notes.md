# C7 Integration Notes — frontend participant interaction (AC-004/005/006/012)

GREEN must build the **register** and **per-match bet** flows. The objective gate
is `cd frontend && pnpm build` exiting 0. Build on the C6 scaffold; do not rewrite
`sui.ts`, `dapp-kit.ts`, `providers.tsx`, `layout.tsx`, or `page.tsx`.

## Files to create (GREEN)

- `frontend/src/lib/tx.ts` — PTB builders.
- `frontend/src/components/RegisterButton.tsx`
- `frontend/src/components/MatchList.tsx`
- `frontend/src/components/BetForm.tsx`

Wire `RegisterButton` + `MatchList` into the interactive tree (mount them inside
`PoolView` or `AppShell` — both are already `'use client'` and behind the
`ssr:false` dynamic import in `page.tsx`). If they are never imported, the build
type-checks trivially and the cycle has not actually exercised the flow.

## SDK 2.0 rewrite path — already chosen in C6 (DO NOT regress)

This project took the **rewrite** path (see C6 integration_notes). Installed:
`@mysten/sui@2.17.0`, `@mysten/dapp-kit-react@2.0.3`, `@mysten/dapp-kit-core@1.3.2`.

- Build PTBs with `Transaction` from `@mysten/sui/transactions`.
- Get the account: `useCurrentAccount()` from `@mysten/dapp-kit-react`
  (returns `{ address, ... } | null`).
- Get the read client: `useCurrentClient()` (a `SuiGrpcClient`) for devInspect /
  state reads. Reuse `fetchPoolState` from `@/lib/sui`.
- **Sign + execute**: get the dAppKit instance with `useDAppKit()` from
  `@mysten/dapp-kit-react`, then
  `await dAppKit.signAndExecuteTransaction({ transaction })`.
  The result is a discriminated union — check `result.FailedTransaction` and
  read `result.Transaction.digest` on success. Sender is set automatically; do
  NOT call `tx.setSender`.

> ⚠️ Briefing divergence: the C7 task brief named `useSignAndExecuteTransaction`
> (the classic React-Query dapp-kit hook). That hook does NOT exist in the
> installed dapp-kit-react 2.0.3 rewrite. Use `useDAppKit().signAndExecuteTransaction`
> as above (verified against `~/.claude/sui-pilot/.ts-sdk-docs/dapp-kit/react/hooks/use-dapp-kit.mdx`
> and `.../actions/sign-and-execute-transaction.mdx`). If you instead pin classic
> `@mysten/dapp-kit`, document it like C6 did — but the rewrite is the project's
> standing decision.

## Exported function signatures expected by the tests

`frontend/src/lib/tx.ts` must export (names are load-bearing — the RED probe and
GREEN wiring import these):

```ts
import { Transaction } from '@mysten/sui/transactions';

// AC-004 — register, paying EXACTLY entry_fee Coin<T> escrowed to the pot.
export function buildRegisterTx(args: {
  packageId: string;
  poolId: string;
  coinType: string;       // e.g. "0x2::sui::SUI" (deployment.pool.coinType)
  entryFeeMist: bigint;   // deployment.pool.entryFeeMist / pool.entryFeeMist
}): Transaction;

// AC-005/006 — place exactly one bet on a match.
export function buildPlaceBetTx(args: {
  packageId: string;
  poolId: string;
  competitionId: string;  // deployment.competitionId (frozen Competition)
  coinType: string;
  matchIdx: number | bigint;
  selection: number;      // 0=home, 1=draw, 2=away
}): Transaction;
```

(An object-arg shape is suggested for clarity; a positional shape is acceptable
as long as the two export names exist and the PTBs are correct.)

### buildRegisterTx coin-split logic (AC-004 — critical)

The entry fee is paid by splitting EXACTLY `entryFeeMist` off the gas coin — never
the whole coin, or `pool::register` aborts `EWrongFee` (asserts
`payment.value() == entry_fee`). The split amount is a `tx.pure.u64(entryFeeMist)`:

```ts
const tx = new Transaction();
const [fee] = tx.splitCoins(tx.gas, [tx.pure.u64(entryFeeMist)]);
tx.moveCall({
  target: `${packageId}::pool::register`,
  typeArguments: [coinType],
  arguments: [tx.object(poolId), fee],   // pool is a SHARED MUTABLE object ref
});
```

`tx.object(poolId)` resolves the shared Pool; the runtime supplies it as `&mut`.

### buildPlaceBetTx (AC-005/006)

On-chain signature (sources/betting.move):
`place_bet<T>(pool: &mut Pool<T>, competition: &Competition, match_idx: u64, selection: u8, clock: &Clock, ctx)`.

```ts
const tx = new Transaction();
tx.moveCall({
  target: `${packageId}::betting::place_bet`,
  typeArguments: [coinType],
  arguments: [
    tx.object(poolId),          // &mut Pool<T> (shared)
    tx.object(competitionId),   // &Competition (FROZEN / immutable — tx.object resolves it)
    tx.pure.u64(matchIdx),
    tx.pure.u8(selection),
    tx.object('0x6'),           // the system Clock (0x6); '0x6' or normalizeSuiAddress
  ],
});
```

The competition is a frozen (immutable) object — `tx.object(competitionId)` is the
correct way to reference it; no special immutable handling is needed.

## Selection encoding (AC-005)

Mirror the on-chain sentinels exactly (sources/betting.move):

| Outcome | u8 | accessor |
|---|---|---|
| Home win | `0` | `betting::selection_home()` |
| Draw     | `1` | `betting::selection_draw()` |
| Away win | `2` | `betting::selection_away()` |

`betting::place_bet` asserts `selection <= 2` (`EInvalidSelection`) and rejects
`DRAW` on a knockout match (`EDrawOnKnockout`). Define these as TS constants
(e.g. in tx.ts or a small shared module); do not hard-code bare numbers in JSX.

## Round kind: group (1X2) vs knockout (winner-only) — AC-005

A match's round kind comes from the **Competition**, not the pool. To know whether
a match is knockout you need `competition.round_is_knockout(roundIdx)` and
`competition.match_round(matchIdx)`. Two viable strategies:

1. **deployment.json shortcut** — `deployment.competition.rounds` is the ordered
   list `["Group","R32","R16","QF","SF","Final"]`; everything except index 0
   ("Group") is knockout. Cheap, no chain read. Adequate for the demo pool.
2. **Chain read** — devInspect `competition::round_is_knockout` /
   `competition::match_round`, or read the frozen Competition object's `json`
   (rounds vector has a `knockout: bool` per round; matches have a `round` index).

Either is acceptable for the gate. If reading the Competition object, tolerate the
flattened/nested gRPC `json` shape the way `sui.ts` already does (`asNumber`,
`asAddress`, etc. patterns) and never throw on an odd shape.

`BetForm` must therefore render:
- **Group match** → three radios/buttons: Home / Draw / Away.
- **Knockout match** → two only: Home / Away (Draw must be absent/unselectable).

## Disabled-control rules (AC-004/005/006) — the heart of C7

A bet/register control must be DISABLED (not merely error on submit) when:

**RegisterButton:**
- no wallet connected (`useCurrentAccount()` is null), or
- `isRegistered(pool, account.address)` is true (`@/lib/sui`), or
- pool not Active (`pool.state !== POOL_STATE.ACTIVE`, i.e. Configuring/Concluded).

**BetForm / per-match bet control:**
- viewer unregistered → disabled (mirror `ENotRegistered`).
- viewer already has a bet on that match → disabled + show existing pick (mirror
  `EAlreadyBet`). Read via `pool::has_bet<T>(pool, who, matchIdx)` and
  `pool::bet_selection<T>(...)` through devInspect, or track locally after submit.
- round not OPEN → disabled (mirror `ERoundLocked`). Use
  `roundStatus(state, currentRound, roundIdx)` from `@/lib/sui` — only the
  `currentRound` is OPEN; earlier are RESOLVED, later are LOCKED.
- window closed → disabled (mirror `EWindowClosed`). The window closes exactly
  `WINDOW_CLOSE_LEAD_MS = 60_000` ms (60s) before the **earliest kickoff among
  that round's matches**. Compute the earliest kickoff over all matches with
  `match_round === roundIdx` from the Competition's `match_kickoff_ms`, then
  disable when `Date.now() >= earliestKickoffMs - 60_000`. Mirror
  `betting::window_close_lead_ms()` rather than hard-coding `60000`.
- draw chosen on a knockout match → not offered at all (see round kind above).

The on-chain abort codes you are shadowing (for comments / parity):
`ENotRegistered=100, EAlreadyBet=101, EDrawOnKnockout=102, EInvalidSelection=103,`
`EWindowClosed=104, ERoundLocked=105, EWrongCompetition=106`.

## Viewer score via devInspect (completes the C6 TODO) — AC-012

C6 deferred per-participant score because `scores: Table<address,u64>` is not in
the inline `json`. Read it with a **devInspect / dry-run** of the view function:

`pool::score_of<T>(p: &Pool<T>, who: address): u64` (sources/pool.move:494).

With a `SuiGrpcClient` build a tiny PTB calling `pool::score_of` with
`typeArguments: [coinType]`, `arguments: [tx.object(poolId), tx.pure.address(addr)]`,
run it through the client's devInspect/simulate path, and BCS-decode the returned
`u64`. Surface it next to "Your status" in `PoolView`. A read failure must degrade
gracefully (show "—" / "unavailable"), never crash — same discipline as
`fetchPoolState`'s `available:false`. (`is_registered<T>` could likewise be read
via devInspect for table-accurate membership, but the existing vector-membership
`isRegistered` is fine for the demo pool.)

## Pool / Competition field reference (from sources/)

- `pool::register<T>(pool: &mut Pool<T>, payment: Coin<T>, ctx)` — asserts
  `payment.value() == entry_fee` (`EWrongFee`) and not-already-registered
  (`EAlreadyRegistered`); escrows `payment` into `pot`.
- `pool::entry_fee<T> -> u64`, `pool::pot_value<T> -> u64`,
  `pool::participant_count<T> -> u64`, `pool::current_round<T> -> u64`,
  `pool::state<T> -> u8`, `pool::is_registered<T>(p, who) -> bool`,
  `pool::has_bet<T>(p, who, match_idx) -> bool`,
  `pool::bet_selection<T>(p, who, match_idx) -> u8`,
  `pool::round_status<T>(p, round_idx) -> u8`,
  `pool::round_open()/round_locked()/round_resolved() -> u8`,
  `pool::score_of<T>(p, who) -> u64`.
- `competition::match_round(c, idx) -> u64`,
  `competition::round_is_knockout(c, idx) -> bool`,
  `competition::match_kickoff_ms(c, idx) -> u64`,
  `competition::match_count(c) -> u64`, `competition::round_count(c) -> u64`,
  `competition::match_slots(c, idx) -> (u64, u64)`,
  `competition::team_name(c, idx) -> vector<u8>`.
- `betting::place_bet<T>(pool, competition, match_idx, selection, clock, ctx)`.
- `betting::selection_home()/selection_draw()/selection_away() -> u8` (0/1/2),
  `betting::window_close_lead_ms() -> u64` (60_000).

## Config source

Use `@/config/deployment.json`: `packageId`, `poolId`, `competitionId`,
`pool.coinType` (`0x2::sui::SUI`), `pool.entryFeeMist` (`"100000000"` string →
`BigInt`), `competition.rounds` for round-kind. `PoolState` from `fetchPoolState`
gives `entryFeeMist` as a bigint already.

## Out of scope for C7 (do not build — later cycles own these)

- Admin/result-submission flows, conclude/finalize, claim (C8).
- E2E wallet automation (C9).

## RED proof recap

A temporary `src/__c7_red_probe.ts` importing the four GREEN modules made
`npx tsc --noEmit` and `pnpm build` fail with TS2307 for all four; probe removed.
GREEN succeeds when those modules exist, are correctly typed, wired into the page
tree, and `cd frontend && pnpm build` exits 0.
