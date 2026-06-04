import type { SuiGrpcClient } from '@mysten/sui/grpc';
import { bcs } from '@mysten/sui/bcs';
import { Transaction } from '@mysten/sui/transactions';
import { normalizeSuiAddress } from '@mysten/sui/utils';

/**
 * Selection sentinels — mirror `betting::selection_home/draw/away`
 * (sources/betting.move:51-61). The on-chain `place_bet` asserts
 * `selection <= SELECTION_AWAY` (`EInvalidSelection`) and rejects `DRAW` on a
 * knockout match (`EDrawOnKnockout`). Never hard-code these raw numbers in JSX.
 */
export const SELECTION_HOME = 0;
export const SELECTION_DRAW = 1;
export const SELECTION_AWAY = 2;

/** A legal selection sentinel (0=home, 1=draw, 2=away). */
export type Selection = typeof SELECTION_HOME | typeof SELECTION_DRAW | typeof SELECTION_AWAY;

/**
 * Betting-window close lead — mirror `betting::window_close_lead_ms()`
 * (sources/betting.move:66). The window closes exactly 60_000 ms before the
 * earliest kickoff among a round's matches; never hard-code `60000` elsewhere.
 */
export const WINDOW_CLOSE_LEAD_MS = 60_000;

/**
 * On-chain abort codes we shadow at the UI layer (sources/betting.move,
 * sources/pool.move). Kept for parity/comments — the UI disables controls
 * rather than relying on these aborts.
 */
export const ABORT = {
  ENotRegistered: 100,
  EAlreadyBet: 101,
  EDrawOnKnockout: 102,
  EInvalidSelection: 103,
  EWindowClosed: 104,
  ERoundLocked: 105,
  EWrongCompetition: 106,
} as const;

/**
 * Build the PTB for `pool::register<T>` (AC-004).
 *
 * The entry fee is paid by splitting EXACTLY `entryFeeMist` off the gas coin —
 * never the whole gas coin — or `pool::register` aborts `EWrongFee`
 * (`payment.value() == entry_fee`, sources/pool.move:246). The split coin is
 * passed as `Coin<T>` and escrowed into the pot.
 *
 * `tx.object(poolId)` resolves the SHARED Pool; the runtime supplies it as
 * `&mut`. Sender is set by the wallet at sign time — do NOT call `tx.setSender`.
 */
export function buildRegisterTx(args: {
  packageId: string;
  poolId: string;
  coinType: string;
  entryFeeMist: bigint;
}): Transaction {
  const { packageId, poolId, coinType, entryFeeMist } = args;
  const tx = new Transaction();
  const [fee] = tx.splitCoins(tx.gas, [tx.pure.u64(entryFeeMist)]);
  tx.moveCall({
    target: `${packageId}::pool::register`,
    typeArguments: [coinType],
    arguments: [tx.object(poolId), fee],
  });
  return tx;
}

/**
 * Build the PTB for `betting::place_bet<T>` (AC-005/006).
 *
 * On-chain signature (sources/betting.move:77):
 * `place_bet<T>(pool: &mut Pool<T>, competition: &Competition, match_idx: u64,
 *  selection: u8, clock: &Clock, ctx)`.
 *
 * - `tx.object(poolId)` — shared `&mut Pool<T>`.
 * - `tx.object(competitionId)` — frozen/immutable `&Competition`.
 * - `tx.object('0x6')` — the system `Clock`.
 */
export function buildPlaceBetTx(args: {
  packageId: string;
  poolId: string;
  competitionId: string;
  coinType: string;
  matchIdx: number | bigint;
  selection: number;
}): Transaction {
  const { packageId, poolId, competitionId, coinType, matchIdx, selection } = args;
  const tx = new Transaction();
  tx.moveCall({
    target: `${packageId}::betting::place_bet`,
    typeArguments: [coinType],
    arguments: [
      tx.object(poolId),
      tx.object(competitionId),
      tx.pure.u64(BigInt(matchIdx)),
      tx.pure.u8(selection),
      tx.object('0x6'),
    ],
  });
  return tx;
}

/**
 * Read a participant's score via a devInspect/simulate of `pool::score_of<T>`
 * (sources/pool.move:494) — completes the C6 score TODO (AC-012).
 *
 * `score_of` is a `public` (non-entry) view returning `u64`; `simulateTransaction`
 * with `checksEnabled: false` is the SDK 2.0 replacement for the old
 * `devInspectTransactionBlock`. The single returned `u64` is BCS-decoded from
 * the first command's first return value.
 *
 * Never throws: a read failure / odd shape returns `null` so the UI can show
 * "—" / "unavailable", matching `fetchPoolState`'s `available: false` discipline.
 */
export async function fetchViewerScore(
  client: SuiGrpcClient,
  args: { packageId: string; poolId: string; coinType: string; who: string },
): Promise<bigint | null> {
  const { packageId, poolId, coinType, who } = args;
  const tx = new Transaction();
  tx.moveCall({
    target: `${packageId}::pool::score_of`,
    typeArguments: [coinType],
    arguments: [tx.object(poolId), tx.pure.address(normalizeSuiAddress(who))],
  });

  try {
    const res = await client.core.simulateTransaction({
      transaction: tx,
      checksEnabled: false,
      include: { commandResults: true },
    });
    const returned = res.commandResults?.[0]?.returnValues?.[0]?.bcs;
    if (!returned) return null;
    // `bcs.U64.parse` yields a decimal string; widen to bigint for the caller.
    return BigInt(bcs.U64.parse(returned));
  } catch {
    return null;
  }
}

/**
 * Existing-bet state for a (viewer, match), read via devInspect/simulate of
 * `pool::has_bet<T>` and `pool::bet_selection<T>` (sources/pool.move:267,271).
 * `selection` is only populated when `hasBet` is true. A read failure degrades
 * to `{ hasBet: false, selection: null }` (caller treats it as "no known bet").
 */
export interface ExistingBet {
  hasBet: boolean;
  selection: number | null;
}

/**
 * Read whether `who` has already bet on `matchIdx`, and the chosen selection,
 * via a single simulated PTB that calls both view functions. Never throws.
 */
export async function fetchExistingBet(
  client: SuiGrpcClient,
  args: {
    packageId: string;
    poolId: string;
    coinType: string;
    who: string;
    matchIdx: number | bigint;
  },
): Promise<ExistingBet> {
  const { packageId, poolId, coinType, who, matchIdx } = args;
  const addr = normalizeSuiAddress(who);
  const idx = BigInt(matchIdx);

  const tx = new Transaction();
  tx.moveCall({
    target: `${packageId}::pool::has_bet`,
    typeArguments: [coinType],
    arguments: [tx.object(poolId), tx.pure.address(addr), tx.pure.u64(idx)],
  });
  tx.moveCall({
    target: `${packageId}::pool::bet_selection`,
    typeArguments: [coinType],
    arguments: [tx.object(poolId), tx.pure.address(addr), tx.pure.u64(idx)],
  });

  try {
    const res = await client.core.simulateTransaction({
      transaction: tx,
      checksEnabled: false,
      include: { commandResults: true },
    });
    const hasBetBcs = res.commandResults?.[0]?.returnValues?.[0]?.bcs;
    if (!hasBetBcs) return { hasBet: false, selection: null };
    const hasBet = bcs.Bool.parse(hasBetBcs);
    if (!hasBet) return { hasBet: false, selection: null };
    // `bet_selection` aborts when there is no bet, so its result is only valid
    // (present) when `has_bet` was true.
    const selBcs = res.commandResults?.[1]?.returnValues?.[0]?.bcs;
    const selection = selBcs ? bcs.U8.parse(selBcs) : null;
    return { hasBet: true, selection };
  } catch {
    return { hasBet: false, selection: null };
  }
}
