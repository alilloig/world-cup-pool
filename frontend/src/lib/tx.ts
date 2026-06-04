import { bcs } from '@mysten/sui/bcs';
import type { SuiGrpcClient } from '@mysten/sui/grpc';
import { Transaction } from '@mysten/sui/transactions';
import { normalizeSuiAddress, SUI_CLOCK_OBJECT_ID } from '@mysten/sui/utils';

import deployment from '@/config/deployment.json';

/**
 * On-chain bet selection sentinels (sources/betting.move
 * `selection_home/draw/away`). Mirrored here so JSX never hard-codes a bare
 * number. `place_bet` asserts `selection <= SELECTION_AWAY` (`EInvalidSelection`)
 * and rejects `SELECTION_DRAW` on a knockout match (`EDrawOnKnockout`).
 */
export const SELECTION_HOME = 0;
export const SELECTION_DRAW = 1;
export const SELECTION_AWAY = 2;

/** A legal bet selection (0=home, 1=draw, 2=away). */
export type Selection =
  | typeof SELECTION_HOME
  | typeof SELECTION_DRAW
  | typeof SELECTION_AWAY;

/**
 * The betting window closes this many ms before a round's earliest kickoff
 * (mirrors `betting::window_close_lead_ms()` = 60_000). The on-chain guard is
 * additive: `now + WINDOW_CLOSE_LEAD_MS < first_kickoff` (`EWindowClosed`), so
 * the window is closed once `now + WINDOW_CLOSE_LEAD_MS >= first_kickoff`.
 */
export const WINDOW_CLOSE_LEAD_MS = 60_000;

/**
 * On-chain abort codes shadowed by the disabled-control UI (sources/betting.move):
 * `ENotRegistered=100`, `EAlreadyBet=101`, `EDrawOnKnockout=102`,
 * `EInvalidSelection=103`, `EWindowClosed=104`, `ERoundLocked=105`,
 * `EWrongCompetition=106`. The UI disables a control rather than letting the move
 * call abort with these, so the numbers themselves are documentation-only.
 */

/** Arguments for {@link buildRegisterTx}. */
export interface BuildRegisterTxArgs {
  packageId: string;
  poolId: string;
  /** Fully-qualified Coin type tag, e.g. `0x2::sui::SUI`. */
  coinType: string;
  /** Exact entry fee in MIST — split off the gas coin, never the whole coin. */
  entryFeeMist: bigint;
}

/**
 * Build a PTB that registers the signer in the pool by paying EXACTLY
 * `entryFeeMist` (AC-004).
 *
 * The fee is split off the gas coin with `tx.splitCoins(tx.gas, [exact])` so the
 * `Coin<T>` handed to `pool::register` has value `== entry_fee`; paying the whole
 * gas coin would abort `EWrongFee` (`payment.value() == entry_fee`). The pool is
 * a shared object passed as `&mut`; the sender is set by the wallet/dApp Kit at
 * execution time (do NOT call `tx.setSender`).
 */
export function buildRegisterTx(args: BuildRegisterTxArgs): Transaction {
  const { packageId, poolId, coinType, entryFeeMist } = args;
  const tx = new Transaction();
  const [feeCoin] = tx.splitCoins(tx.gas, [tx.pure.u64(entryFeeMist)]);
  tx.moveCall({
    target: `${packageId}::pool::register`,
    typeArguments: [coinType],
    arguments: [tx.object(poolId), feeCoin],
  });
  return tx;
}

/** Arguments for {@link buildPlaceBetTx}. */
export interface BuildPlaceBetTxArgs {
  packageId: string;
  poolId: string;
  /** Frozen (immutable) `Competition` object id this pool plays over. */
  competitionId: string;
  coinType: string;
  matchIdx: number | bigint;
  /** 0=home, 1=draw, 2=away (`SELECTION_*`). */
  selection: Selection;
}

/**
 * Build a PTB that places exactly one bet on a match (AC-005/006).
 *
 * On-chain signature (sources/betting.move):
 * `place_bet<T>(pool: &mut Pool<T>, competition: &Competition, match_idx: u64,
 * selection: u8, clock: &Clock, ctx)`.
 *
 * - `tx.object(poolId)` resolves the shared `Pool<T>` (`&mut`).
 * - `tx.object(competitionId)` resolves the frozen/immutable `Competition`.
 * - the system `Clock` is the well-known `0x6` object.
 *
 * Inputs are range-validated before BCS encoding so the exported builder is
 * self-protecting for any future caller outside the disciplined JSX path: a
 * negative `matchIdx` or a `selection` outside the `SELECTION_*` sentinels throws
 * here (rather than producing a misleading tx). The chain re-asserts both
 * (`EInvalidSelection`, plus `EDrawOnKnockout` for a knockout draw) regardless.
 */
export function buildPlaceBetTx(args: BuildPlaceBetTxArgs): Transaction {
  const { packageId, poolId, competitionId, coinType, matchIdx, selection } =
    args;
  const matchIdxBig = BigInt(matchIdx);
  if (matchIdxBig < 0n) {
    throw new RangeError(`matchIdx must be non-negative, got ${matchIdx}`);
  }
  if (
    selection !== SELECTION_HOME &&
    selection !== SELECTION_DRAW &&
    selection !== SELECTION_AWAY
  ) {
    throw new RangeError(`selection must be one of 0/1/2, got ${selection}`);
  }
  const tx = new Transaction();
  tx.moveCall({
    target: `${packageId}::betting::place_bet`,
    typeArguments: [coinType],
    arguments: [
      tx.object(poolId),
      tx.object(competitionId),
      tx.pure.u64(matchIdxBig),
      tx.pure.u8(selection),
      tx.object(SUI_CLOCK_OBJECT_ID),
    ],
  });
  return tx;
}

/**
 * Read a participant's score via a `simulateTransaction` (devInspect-style)
 * call to `pool::score_of<T>(p, who) -> u64` (sources/pool.move:494), completing
 * the C6 score TODO (AC-012).
 *
 * `score_of` is a non-entry `public fun`, so simulation must run with
 * `checksEnabled: false`. A sender is required for the simulate gas/inputs;
 * `who` is used (the call is read-only and side-effect free). Returns `null` on
 * any read failure or unexpected shape — the caller renders "—" / "unavailable"
 * rather than crashing (same discipline as `fetchPoolState`).
 */
export async function fetchViewerScore(
  client: SuiGrpcClient,
  who: string,
): Promise<bigint | null> {
  try {
    const address = normalizeSuiAddress(who);
    const tx = new Transaction();
    tx.setSender(address);
    tx.moveCall({
      target: `${deployment.packageId}::pool::score_of`,
      typeArguments: [deployment.pool.coinType],
      arguments: [tx.object(deployment.poolId), tx.pure.address(address)],
    });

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
 * On-chain no-team sentinel for an unresolved knockout seeding slot
 * (sources/competition.move `NO_TEAM` = `u64::MAX`). Mirrored here so the admin
 * seeding UI can default an unknown slot to it; the chain accepts each seeding
 * entry only when `entry < team_count || entry == NO_TEAM` (`EBadResults`).
 */
export const NO_TEAM_SENTINEL = 18446744073709551615n;

/** Arguments for {@link buildSubmitGroupResultsTx}. */
export interface BuildSubmitGroupResultsTxArgs {
  packageId: string;
  poolId: string;
  /** PoolCap object id (`deployment.poolCap`) — gates the admin call. */
  capId: string;
  /** Frozen `Competition` object id this pool plays over. */
  competitionId: string;
  coinType: string;
  /** Round being resolved — must equal the pool's `current_round` (0 = group). */
  roundIdx: number | bigint;
  /** One u8 per match in order, each 0=HOME / 1=DRAW / 2=AWAY. */
  winners: number[];
  /**
   * Ordered team indices feeding the next (first knockout) round, length
   * `2 * next_round_matches`, layout `[m0.home, m0.away, m1.home, m1.away, ...]`.
   * Each entry `< team_count` OR `== NO_TEAM_SENTINEL`.
   */
  seeding: bigint[];
}

/**
 * Build a PTB that submits the GROUP round results + next-round seeding
 * (AC — admin flow). PoolCap-gated: the cap is passed by reference and the move
 * call asserts `cap.pool_id == object::id(pool)` (`EWrongCap`).
 *
 * On-chain signature (sources/pool.move):
 * `submit_group_results<T>(pool: &mut Pool<T>, cap: &PoolCap, competition:
 * &Competition, round_idx: u64, winners: vector<u8>, seeding: vector<u64>, ctx)`.
 * `ctx` is supplied by the runtime — it is NOT a moveCall argument. The pool is a
 * shared object (`&mut`); the sender is set by the wallet at execution time.
 */
export function buildSubmitGroupResultsTx(
  args: BuildSubmitGroupResultsTxArgs,
): Transaction {
  const { packageId, poolId, capId, competitionId, coinType, roundIdx, winners, seeding } =
    args;
  const tx = new Transaction();
  tx.moveCall({
    target: `${packageId}::pool::submit_group_results`,
    typeArguments: [coinType],
    arguments: [
      tx.object(poolId),
      tx.object(capId),
      tx.object(competitionId),
      tx.pure.u64(BigInt(roundIdx)),
      tx.pure.vector('u8', winners),
      tx.pure.vector('u64', seeding),
    ],
  });
  return tx;
}

/** Arguments for {@link buildSubmitKnockoutResultsTx}. */
export interface BuildSubmitKnockoutResultsTxArgs {
  packageId: string;
  poolId: string;
  capId: string;
  competitionId: string;
  coinType: string;
  roundIdx: number | bigint;
  /** One u8 per match in order, each 0=HOME / 2=AWAY ONLY (DRAW=1 rejected). */
  winners: number[];
}

/**
 * Build a PTB that submits a KNOCKOUT round's results (AC — admin flow).
 * PoolCap-gated (`EWrongCap`). No seeding param — knockout slots are derived
 * on-chain from the resolved winners.
 *
 * On-chain signature (sources/pool.move):
 * `submit_knockout_results<T>(pool: &mut Pool<T>, cap: &PoolCap, competition:
 * &Competition, round_idx: u64, winners: vector<u8>, ctx)`. `ctx` is runtime-
 * supplied (NOT a moveCall argument). Each winner is 0=HOME / 2=AWAY; a DRAW
 * (1) aborts `EBadResults` on chain.
 */
export function buildSubmitKnockoutResultsTx(
  args: BuildSubmitKnockoutResultsTxArgs,
): Transaction {
  const { packageId, poolId, capId, competitionId, coinType, roundIdx, winners } =
    args;
  const tx = new Transaction();
  tx.moveCall({
    target: `${packageId}::pool::submit_knockout_results`,
    typeArguments: [coinType],
    arguments: [
      tx.object(poolId),
      tx.object(capId),
      tx.object(competitionId),
      tx.pure.u64(BigInt(roundIdx)),
      tx.pure.vector('u8', winners),
    ],
  });
  return tx;
}

/** Arguments for {@link buildConcludeTx}. */
export interface BuildConcludeTxArgs {
  packageId: string;
  poolId: string;
  capId: string;
  coinType: string;
}

/**
 * Build a PTB that concludes the pool (AC — admin flow). PoolCap-gated
 * (`EWrongCap`). Aborts on chain unless every round is resolved
 * (`ENotAllResolved`) and the pool is still `ACTIVE` (`ENotConcluded`).
 *
 * On-chain signature (sources/pool.move):
 * `conclude<T>(pool: &mut Pool<T>, cap: &PoolCap)`.
 */
export function buildConcludeTx(args: BuildConcludeTxArgs): Transaction {
  const { packageId, poolId, capId, coinType } = args;
  const tx = new Transaction();
  tx.moveCall({
    target: `${packageId}::pool::conclude`,
    typeArguments: [coinType],
    arguments: [tx.object(poolId), tx.object(capId)],
  });
  return tx;
}

/** Arguments for {@link buildClaimTx}. */
export interface BuildClaimTxArgs {
  packageId: string;
  poolId: string;
  coinType: string;
  /** The sender's address — the returned `Coin<T>` is transferred back to it. */
  sender: string;
}

/**
 * Build a PTB that claims the signer's prize share (AC — participant flow).
 * Sender-based, NOT cap-gated.
 *
 * On-chain signature (sources/pool.move): `claim<T>(pool: &mut Pool<T>, ctx):
 * Coin<T>` — `ctx` is runtime-supplied (NOT a moveCall argument). `claim`
 * RETURNS the coin, so the same PTB must transfer it back to the sender;
 * otherwise the returned value is unused and the PTB is invalid. Aborts on chain
 * unless the pool is `CONCLUDED` (`ENotConcluded`), the signer has a non-zero
 * claimable share (`ENothingToClaim`), and has not already claimed
 * (`EAlreadyClaimed`).
 */
export function buildClaimTx(args: BuildClaimTxArgs): Transaction {
  const { packageId, poolId, coinType, sender } = args;
  const tx = new Transaction();
  const [coin] = tx.moveCall({
    target: `${packageId}::pool::claim`,
    typeArguments: [coinType],
    arguments: [tx.object(poolId)],
  });
  tx.transferObjects([coin], normalizeSuiAddress(sender));
  return tx;
}

/** Arguments for {@link fetchClaimInfo}. */
export interface FetchClaimInfoArgs {
  packageId: string;
  poolId: string;
  coinType: string;
  /** Address whose claim eligibility is read. */
  who: string;
}

/** A participant's claim eligibility, read via simulate (devInspect-style). */
export interface ClaimInfo {
  /** Claimable prize in MIST — 0n when there is no record / nothing to claim. */
  claimableMist: bigint;
  /** Whether the participant has already claimed. */
  hasClaimed: boolean;
  /** 1-based final rank, only read when a record exists; `null` otherwise. */
  rank: number | null;
}

/**
 * Read a participant's claim eligibility via two `simulateTransaction`
 * (devInspect-style) reads of `pool::claimable_share<T>(p, who) -> u64` and
 * `pool::has_claimed<T>(p, who) -> bool` (both null-safe on chain). Mirrors
 * `fetchViewerScore`: a sender is required for the simulate, `checksEnabled` is
 * false (the getters are non-entry `public fun`), and any read failure / odd
 * shape returns `null` so the caller renders an "unavailable" state rather than
 * crashing.
 *
 * `rank_of` ABORTS when no record exists, so it is only read when the
 * participant has a non-zero claimable share or has already claimed (i.e. a
 * record provably exists); otherwise `rank` is left `null`.
 */
export async function fetchClaimInfo(
  client: SuiGrpcClient,
  args: FetchClaimInfoArgs,
): Promise<ClaimInfo | null> {
  const { packageId, poolId, coinType, who } = args;
  try {
    const address = normalizeSuiAddress(who);
    const tx = new Transaction();
    tx.setSender(address);
    tx.moveCall({
      target: `${packageId}::pool::claimable_share`,
      typeArguments: [coinType],
      arguments: [tx.object(poolId), tx.pure.address(address)],
    });
    tx.moveCall({
      target: `${packageId}::pool::has_claimed`,
      typeArguments: [coinType],
      arguments: [tx.object(poolId), tx.pure.address(address)],
    });

    const res = await client.core.simulateTransaction({
      transaction: tx,
      checksEnabled: false,
      include: { commandResults: true },
    });

    const claimableRaw = res.commandResults?.[0]?.returnValues?.[0]?.bcs;
    const claimedRaw = res.commandResults?.[1]?.returnValues?.[0]?.bcs;
    if (!claimableRaw || !claimedRaw) return null;
    const claimableMist = BigInt(bcs.U64.parse(claimableRaw));
    const hasClaimed = bcs.Bool.parse(claimedRaw);

    // A record provably exists once there is something to claim or it was
    // already claimed — only then is `rank_of` safe to read (it aborts on a
    // missing record). Best-effort: a rank read failure leaves `rank` null.
    let rank: number | null = null;
    if (claimableMist > 0n || hasClaimed) {
      try {
        const rankTx = new Transaction();
        rankTx.setSender(address);
        rankTx.moveCall({
          target: `${packageId}::pool::rank_of`,
          typeArguments: [coinType],
          arguments: [rankTx.object(poolId), rankTx.pure.address(address)],
        });
        const rankRes = await client.core.simulateTransaction({
          transaction: rankTx,
          checksEnabled: false,
          include: { commandResults: true },
        });
        const rankRaw = rankRes.commandResults?.[0]?.returnValues?.[0]?.bcs;
        if (rankRaw) rank = Number(bcs.U64.parse(rankRaw));
      } catch {
        rank = null;
      }
    }

    return { claimableMist, hasClaimed, rank };
  } catch {
    return null;
  }
}

/** A viewer's existing bet on one match: whether it exists and (if so) the pick. */
export interface ExistingBet {
  matchIdx: number;
  hasBet: boolean;
  /** The chosen `SELECTION_*` value when `hasBet` is true; otherwise null. */
  selection: Selection | null;
}

/**
 * Batch-read the viewer's existing bets for a set of matches via a single
 * `simulateTransaction` (AC-005 "one bet per match"). For each match index we
 * append a `pool::has_bet<T>` call and a guarded `pool::bet_selection<T>` call,
 * then decode the per-command return values in order.
 *
 * `bet_selection` aborts (`ENoBet`) when no bet exists, so we only trust its
 * decoded value when the paired `has_bet` returned true — the simulate runs all
 * commands but an aborting command leaves no return value, which the
 * optional-chaining below tolerates. Returns an empty map on any read failure
 * (the UI then relies on locally-tracked post-submit state and the on-chain
 * guard as the real backstop) — never throws.
 */
export async function fetchExistingBets(
  client: SuiGrpcClient,
  who: string,
  matchIdxs: number[],
): Promise<Map<number, ExistingBet>> {
  const result = new Map<number, ExistingBet>();
  if (matchIdxs.length === 0) return result;
  try {
    const address = normalizeSuiAddress(who);
    const tx = new Transaction();
    tx.setSender(address);
    for (const matchIdx of matchIdxs) {
      tx.moveCall({
        target: `${deployment.packageId}::pool::has_bet`,
        typeArguments: [deployment.pool.coinType],
        arguments: [
          tx.object(deployment.poolId),
          tx.pure.address(address),
          tx.pure.u64(BigInt(matchIdx)),
        ],
      });
    }

    const res = await client.core.simulateTransaction({
      transaction: tx,
      checksEnabled: false,
      include: { commandResults: true },
    });
    const cmds = res.commandResults;
    if (!cmds) return result;

    matchIdxs.forEach((matchIdx, i) => {
      const raw = cmds[i]?.returnValues?.[0]?.bcs;
      const hasBet = raw ? bcs.Bool.parse(raw) : false;
      result.set(matchIdx, { matchIdx, hasBet, selection: null });
    });

    // Second pass: resolve the selection for matches that DO have a bet.
    const withBet = matchIdxs.filter((m) => result.get(m)?.hasBet);
    if (withBet.length > 0) {
      const selTx = new Transaction();
      selTx.setSender(address);
      for (const matchIdx of withBet) {
        selTx.moveCall({
          target: `${deployment.packageId}::pool::bet_selection`,
          typeArguments: [deployment.pool.coinType],
          arguments: [
            selTx.object(deployment.poolId),
            selTx.pure.address(address),
            selTx.pure.u64(BigInt(matchIdx)),
          ],
        });
      }
      const selRes = await client.core.simulateTransaction({
        transaction: selTx,
        checksEnabled: false,
        include: { commandResults: true },
      });
      const selCmds = selRes.commandResults;
      if (selCmds) {
        withBet.forEach((matchIdx, i) => {
          const raw = selCmds[i]?.returnValues?.[0]?.bcs;
          if (!raw) return;
          const sel = bcs.U8.parse(raw);
          const existing = result.get(matchIdx);
          if (existing && (sel === 0 || sel === 1 || sel === 2)) {
            result.set(matchIdx, { ...existing, selection: sel });
          }
        });
      }
    }
  } catch {
    return result;
  }
  return result;
}
