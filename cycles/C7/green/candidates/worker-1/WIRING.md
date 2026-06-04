# worker-1 candidate — orchestrator wiring notes (C7)

## Files this candidate provides (mirror `frontend/src/...`)

| candidate path | maps to | new/changed |
|---|---|---|
| `lib/tx.ts` | `frontend/src/lib/tx.ts` | **NEW** (a files_affected) |
| `components/RegisterButton.tsx` | `frontend/src/components/RegisterButton.tsx` | **NEW** (a files_affected) |
| `components/MatchList.tsx` | `frontend/src/components/MatchList.tsx` | **NEW** (a files_affected) |
| `components/BetForm.tsx` | `frontend/src/components/BetForm.tsx` | **NEW** (a files_affected) |
| `lib/competition.ts` | `frontend/src/lib/competition.ts` | **NEW (extra helper)** — see note below |
| `components/PoolView.tsx` | `frontend/src/components/PoolView.tsx` | **CHANGED (wiring)** — replaces the C6 PoolView |

## The one edit the orchestrator must apply (page wiring — T-C7-12)

Replace `frontend/src/components/PoolView.tsx` with this candidate's
`components/PoolView.tsx`. The change vs the C6 baseline is additive:

1. Imports `RegisterButton`, `MatchList`, and `fetchViewerScore` (`@/lib/tx`).
2. Wraps the existing card in a fragment and appends `<MatchList pool={pool} />`.
3. Mounts `<RegisterButton pool={pool} onRegistered={loadPool} />` inside the card.
4. Reads the viewer score via `fetchViewerScore` (devInspect of `pool::score_of<T>`)
   and surfaces it next to "Your status" (completes the C6 score TODO — AC-012/T-C7-14).
5. Adds a Configuring-state notice (T-C7-15).

`AppShell.tsx` already renders `<PoolView />`, so no AppShell edit is needed — the
new tree is reachable through the existing `ssr:false` dynamic import in `page.tsx`.

No edits to `sui.ts`, `dapp-kit.ts`, `providers.tsx`, `layout.tsx`, `page.tsx`
(per integration_notes "do not rewrite").

## Extra helper module: `lib/competition.ts`

The brief listed 4 files_affected (tx.ts + 3 components). `MatchList` needs the
competition's rounds/matches/kickoffs to derive round status, knockout-kind, and
the 60s window-close. Rather than overload `tx.ts` with object-read parsing, I
put that read+parse in a small sibling `lib/competition.ts` (same `available:false`
shape-tolerant discipline as `sui.ts`). The orchestrator should copy it to
`frontend/src/lib/competition.ts`. If the orchestrator prefers to keep strictly to
the 4 files, the contents of `competition.ts` could instead be inlined into `tx.ts`
— but a separate module keeps `tx.ts` as pure PTB-builders + view-reads.

## API decisions confirmed against installed types

- **Signing**: `useDAppKit().signAndExecuteTransaction({ transaction })` (no
  React-Query `useSignAndExecuteTransaction` in dapp-kit-react 2.0.3). Confirmed in
  `~/.claude/sui-pilot/.ts-sdk-docs/dapp-kit/react/hooks/use-dapp-kit.mdx:47`
  and against `@mysten/dapp-kit-core/dist/index.d.mts:20-24`. Result is the
  discriminated union `TransactionResultWithEffects`; check `result.FailedTransaction`,
  read `result.Transaction.digest` on success (`status.error?.message` is a string).
- **Reads/account/client**: `useCurrentAccount()` / `useCurrentClient()` (the latter
  is the same `SuiGrpcClient` the C6 `PoolView` already passes to `fetchPoolState`).
- **devInspect**: `client.core.simulateTransaction({ transaction, checksEnabled:false,
  include:{ commandResults:true } })`; decode `res.commandResults[0].returnValues[0].bcs`
  (a `Uint8Array`) with `bcs.U64 / bcs.U8 / bcs.Bool`. Confirmed against
  `@mysten/sui/dist/client/types.d.mts` (`CommandResult.returnValues[].bcs: Uint8Array`)
  and the SDK doc `sui/migrations/sui-2.0/json-rpc-migration.mdx:84-89`.
  NB: `bcs.U64.parse` returns a decimal **string** → widened to `bigint` via `BigInt(...)`.

## Move signatures confirmed from sources/

- `pool::register<T>(pool: &mut Pool<T>, payment: Coin<T>, ctx)` — sources/pool.move:244;
  asserts `payment.value() == entry_fee` (`EWrongFee`), so split EXACTLY `entryFeeMist`.
- `betting::place_bet<T>(pool: &mut Pool<T>, competition: &Competition, match_idx: u64,
  selection: u8, clock: &Clock, ctx)` — sources/betting.move:77 (arg order is
  pool, competition, match_idx, selection, clock → matches the PTB).
- `betting::selection_home/draw/away() = 0/1/2` — sources/betting.move:51-61.
- `betting::window_close_lead_ms() = 60_000` — sources/betting.move:66.
- `pool::has_bet<T>(p, who, match_idx) -> bool` (pool.move:267),
  `pool::bet_selection<T>(p, who, match_idx) -> u8` (pool.move:271; aborts when no bet),
  `pool::score_of<T>(p, who) -> u64` (pool.move:494).
- `competition::match_round / round_is_knockout / match_kickoff_ms` — competition.move:158-168.

## Design decisions / trade-offs

- **Window-close** is computed from the round's earliest kickoff in `MatchList`
  (`now >= earliestKickoffMs - WINDOW_CLOSE_LEAD_MS`), with a 30s ticking `now` so a
  window closing while the page is open flips controls to disabled (T-C7-10).
- **Round kind** prefers the on-chain `knockout` flag from the frozen Competition's
  `json`, falling back to the deployment.json shortcut (only round 0 "Group" is 1X2).
- **Existing-bet** is read live per match via a single 2-call simulate
  (`has_bet` + `bet_selection`) and also tracked optimistically after a successful
  submit, so the control disables immediately without a re-fetch (T-C7-09).
- **Graceful degradation**: every chain read (`fetchCompetitionState`,
  `fetchViewerScore`, `fetchExistingBet`) returns a safe default instead of throwing,
  matching `fetchPoolState`'s `available:false` discipline (T-C7-14/15).
