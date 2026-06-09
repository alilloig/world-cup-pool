/**
 * Centralized UI visibility rules — "show an element only when it makes sense".
 *
 * Pure derivations over the existing on-chain state signals (no React, no I/O),
 * so `PoolView`, `MatchList`, and `ClaimButton` gate rendering from ONE source
 * of truth instead of each component re-deciding (and disabling-with-a-hint).
 * The philosophy is HIDE-what-can't-apply: a control is rendered only when it is
 * actionable/informative for the current viewer + pool state.
 */
import { POOL_STATE, type PoolState, type RoundStatus } from '@/lib/sui';
import type { ClaimInfo } from '@/lib/tx';

/**
 * The Register control is shown only when the viewer can actually join: a wallet
 * is connected, the pool is ACTIVE (registration is closed while CONFIGURING and
 * after CONCLUDED), and they are not already registered.
 */
export function showRegister(
  pool: PoolState,
  connected: boolean,
  registered: boolean,
): boolean {
  return connected && pool.state === POOL_STATE.ACTIVE && !registered;
}

/** A round is expanded by default only when it is the current/open round. */
export function roundDefaultExpanded(status: RoundStatus): boolean {
  return status === 'OPEN';
}

/**
 * Whether a registered participant can place a bet on this round right now —
 * mirrors the on-chain preconditions (pool ACTIVE, round OPEN, window not
 * closed). Used to decide whether to render bet controls at all (vs. read-only).
 */
export function canBetOnRound(args: {
  poolActive: boolean;
  registered: boolean;
  roundStatus: RoundStatus;
  windowClosed: boolean;
}): boolean {
  return (
    args.poolActive &&
    args.registered &&
    args.roundStatus === 'OPEN' &&
    !args.windowClosed
  );
}

/**
 * The Claim section is shown only after the pool has CONCLUDED and the connected
 * viewer actually has a payout record (something to claim, or already claimed).
 * `info === undefined` (still reading) keeps it hidden until resolved.
 */
export function showClaim(
  pool: PoolState,
  connected: boolean,
  info: ClaimInfo | null | undefined,
): boolean {
  return (
    connected &&
    pool.state === POOL_STATE.CONCLUDED &&
    !!info &&
    (info.claimableMist > 0n || info.hasClaimed)
  );
}
