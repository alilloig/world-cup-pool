import type { SuiGrpcClient } from '@mysten/sui/grpc';

import deployment from '@/config/deployment.json';

/** Pool lifecycle states (sources/pool.move `STATE_*`). */
export const POOL_STATE = {
  CONFIGURING: 0,
  ACTIVE: 1,
  CONCLUDED: 2,
} as const;

/** Per-round status (sources/pool.move `ROUND_*`), derived client-side. */
export type RoundStatus = 'LOCKED' | 'OPEN' | 'RESOLVED';

/** Fully-qualified type tag for the deployed `Pool<0x2::sui::SUI>` object. */
export const POOL_TYPE = `${deployment.packageId}::pool::Pool<${deployment.pool.coinType}>`;

/** MIST per SUI (1e9). */
const MIST_PER_SUI = 1_000_000_000n;

/**
 * Top-level scalar/vector fields of `Pool<T>` as surfaced by the gRPC `json`
 * projection. Tables (participants/scores/bets/slots/payouts) are dynamic
 * fields and are NOT present here — only the inline fields are.
 */
export interface PoolState {
  version: number;
  totalRounds: number;
  state: number;
  currentRound: number;
  entryFeeMist: bigint;
  distributionBps: number[];
  registered: string[];
  participantCount: number;
  potMist: bigint;
}

/** Raw JSON shape returned by gRPC for the inline Pool fields. */
interface PoolJson {
  version: string;
  total_rounds: string;
  state: number;
  current_round: string;
  entry_fee: string;
  distribution: string[];
  registered: string[];
  participant_count: string;
  pot: string;
}

/** Format a MIST amount as a human SUI string (e.g. 100000000 -> "0.1"). */
export function formatMist(mist: bigint): string {
  const whole = mist / MIST_PER_SUI;
  const frac = mist % MIST_PER_SUI;
  if (frac === 0n) return whole.toString();
  const fracStr = frac.toString().padStart(9, '0').replace(/0+$/, '');
  return `${whole.toString()}.${fracStr}`;
}

/**
 * Derive the status of a given round index from the pool's lifecycle state and
 * current round pointer (no stored per-round status field exists on-chain).
 */
export function roundStatus(state: number, currentRound: number, roundIdx: number): RoundStatus {
  if (state === POOL_STATE.CONFIGURING) return 'LOCKED';
  if (roundIdx < currentRound) return 'RESOLVED';
  if (roundIdx === currentRound) return 'OPEN';
  return 'LOCKED';
}

/** Human label for the pool's overall lifecycle state. */
export function stateLabel(state: number): string {
  switch (state) {
    case POOL_STATE.CONFIGURING:
      return 'Configuring (not yet started)';
    case POOL_STATE.ACTIVE:
      return 'Active';
    case POOL_STATE.CONCLUDED:
      return 'Concluded';
    default:
      return `Unknown (${state})`;
  }
}

/**
 * The pool's "round status" headline as required by AC-012: the status of the
 * current round (or a Configuring notice while the pool has not been activated).
 */
export function currentRoundStatus(pool: PoolState): RoundStatus | 'CONFIGURING' {
  if (pool.state === POOL_STATE.CONFIGURING) return 'CONFIGURING';
  return roundStatus(pool.state, pool.currentRound, pool.currentRound);
}

/** Whether `who` appears in the on-chain registered-address list. */
export function isRegistered(pool: PoolState, who: string): boolean {
  return pool.registered.some((addr) => addr === who);
}

/** Narrow an unknown gRPC json blob to the inline Pool fields we read. */
function parsePoolJson(json: Record<string, unknown> | null): PoolState {
  if (!json) {
    throw new Error('Pool object returned no JSON content');
  }
  const j = json as unknown as PoolJson;
  return {
    version: Number(j.version),
    totalRounds: Number(j.total_rounds),
    state: Number(j.state),
    currentRound: Number(j.current_round),
    entryFeeMist: BigInt(j.entry_fee),
    distributionBps: (j.distribution ?? []).map((b) => Number(b)),
    registered: j.registered ?? [],
    participantCount: Number(j.participant_count),
    potMist: BigInt(j.pot),
  };
}

/**
 * Read the deployed demo pool's inline state from chain via the gRPC core API.
 * Reads only top-level fields (entry fee, pot, state, current round,
 * participant count, registered list) — table-backed viewer score requires a
 * devInspect call and is deferred to a later cycle (see integration_notes).
 */
export async function fetchPoolState(client: SuiGrpcClient): Promise<PoolState> {
  const { object } = await client.core.getObject({
    objectId: deployment.poolId,
    include: { json: true },
  });
  return parsePoolJson(object.json);
}
