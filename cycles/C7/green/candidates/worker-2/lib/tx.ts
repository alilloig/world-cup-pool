import type { SuiGrpcClient } from '@mysten/sui/grpc';
import { bcs } from '@mysten/sui/bcs';
import { Transaction } from '@mysten/sui/transactions';

/**
 * On-chain bet selection sentinels, mirrored 1:1 from `betting.move`
 * (`SELECTION_HOME=0`, `SELECTION_DRAW=1`, `SELECTION_AWAY=2`). `place_bet`
 * asserts `selection <= SELECTION_AWAY` (`EInvalidSelection`) and rejects
 * `SELECTION_DRAW` on a knockout match (`EDrawOnKnockout`). Never hard-code the
 * bare numbers in JSX — use these constants.
 */
export const SELECTION_HOME = 0 as const;
export const SELECTION_DRAW = 1 as const;
export const SELECTION_AWAY = 2 as const;

/** A legal bet selection value (0 = home, 1 = draw, 2 = away). */
export type Selection =
  | typeof SELECTION_HOME
  | typeof SELECTION_DRAW
  | typeof SELECTION_AWAY;

/**
 * The betting-window close lead, mirroring `betting::window_close_lead_ms()`
 * (60_000 ms / 60 s). The window closes exactly this long before the earliest
 * kickoff among a round's matches; do not hard-code `60000` elsewhere.
 */
export const WINDOW_CLOSE_LEAD_MS = 60_000 as const;

/** The Sui system `Clock` shared object lives at the well-known address `0x6`. */
const CLOCK_OBJECT_ID = '0x6';

/**
 * Build the PTB that registers the sender into `pool`, paying EXACTLY
 * `entryFeeMist` of `Coin<T>` into the pot (AC-004).
 *
 * `pool::register<T>` asserts `payment.value() == entry_fee` (`EWrongFee`), so
 * the fee MUST be split off the gas coin for exactly `entryFeeMist` — never the
 * whole coin. The sender is set automatically by `signAndExecuteTransaction`.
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
    // pool is a SHARED MUTABLE object; the runtime supplies it as `&mut`.
    arguments: [tx.object(poolId), fee],
  });
  return tx;
}

/**
 * Build the PTB that places a single bet on `matchIdx` for the sender (AC-005,
 * AC-006).
 *
 * On-chain signature (sources/betting.move:77):
 * `place_bet<T>(pool: &mut Pool<T>, competition: &Competition, match_idx: u64,
 *               selection: u8, clock: &Clock, ctx)`.
 *
 * `competition` is a FROZEN (immutable) object — `tx.object(competitionId)` is
 * the correct reference. The `Clock` is the system object at `0x6`.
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
      tx.object(poolId), // &mut Pool<T> (shared)
      tx.object(competitionId), // &Competition (frozen / immutable)
      tx.pure.u64(BigInt(matchIdx)),
      tx.pure.u8(selection),
      tx.object(CLOCK_OBJECT_ID), // &Clock (system, 0x6)
    ],
  });
  return tx;
}

/**
 * Read a participant's pool score by simulating `pool::score_of<T>` — the
 * table-backed score is not in the inline `json` projection, so it requires a
 * devInspect/dry-run (AC-012, completing the C6 TODO).
 *
 * Builds a tiny PTB calling `pool::score_of<T>(pool, who) -> u64`, runs it
 * through the gRPC client's `simulateTransaction` (with `checksEnabled: false`
 * so a non-entry view function is allowed), and BCS-decodes the returned `u64`.
 *
 * Never throws: a read failure / odd shape yields `null` so the UI can render
 * an "unavailable" placeholder — same discipline as `fetchPoolState`.
 */
export async function fetchViewerScore(args: {
  client: SuiGrpcClient;
  packageId: string;
  poolId: string;
  coinType: string;
  who: string;
}): Promise<bigint | null> {
  const { client, packageId, poolId, coinType, who } = args;
  try {
    const tx = new Transaction();
    tx.moveCall({
      target: `${packageId}::pool::score_of`,
      typeArguments: [coinType],
      arguments: [tx.object(poolId), tx.pure.address(who)],
    });
    const result = await client.core.simulateTransaction({
      transaction: tx,
      checksEnabled: false,
      include: { commandResults: true },
    });
    const valueBcs = result.commandResults?.[0]?.returnValues?.[0]?.bcs;
    if (!valueBcs) return null;
    return BigInt(bcs.U64.parse(valueBcs));
  } catch {
    return null;
  }
}
