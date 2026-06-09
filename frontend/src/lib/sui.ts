import type { SuiGrpcClient } from '@mysten/sui/grpc';
import { normalizeSuiAddress } from '@mysten/sui/utils';

import deployment from '@/config/deployment.json';
import { asBigInt, asNumber } from '@/lib/json';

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

/**
 * Result of a pool read. `fetchPoolState` never throws on a missing/odd-shaped
 * `json` projection — it returns `available: false` so the UI can render an
 * "unavailable" state instead of crashing.
 */
export type PoolStateResult =
  | { available: true; pool: PoolState }
  | { available: false; reason: string };

/**
 * Coerce a value that may be a bare `"0x.."` string OR an object wrapper
 * (`{ id: "0x.." }` / `{ value: "0x.." }`) into a plain address string.
 * Defaults to "".
 */
function asAddress(v: unknown): string {
  if (typeof v === 'string') return v;
  if (v && typeof v === 'object') {
    const obj = v as Record<string, unknown>;
    const inner = obj.id ?? obj.value ?? obj.address;
    if (typeof inner === 'string') return inner;
  }
  return '';
}

/** Coerce a possibly-missing array of address-ish values into string[]. */
function asAddressArray(v: unknown): string[] {
  if (!Array.isArray(v)) return [];
  return v.map((e) => asAddress(e)).filter((s) => s.length > 0);
}

/** Coerce a possibly-missing array of number-ish values into number[]. */
function asNumberArray(v: unknown): number[] {
  if (!Array.isArray(v)) return [];
  return v.map((e) => asNumber(e));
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

/**
 * Human label for a derived round status (or the `CONFIGURING` pseudo-status the
 * pool surfaces before activation). Single source of truth shared by the pool
 * headline (`PoolView`) and the per-round match list (`MatchList`).
 */
const ROUND_STATUS_LABEL: Record<RoundStatus | 'CONFIGURING', string> = {
  CONFIGURING: 'Not started (pool is being configured)',
  LOCKED: 'Locked',
  OPEN: 'Open',
  RESOLVED: 'Resolved',
};

/** Human label for a round status; falls back to the raw status string. */
export function roundStatusLabel(status: RoundStatus | 'CONFIGURING'): string {
  return ROUND_STATUS_LABEL[status] ?? status;
}

/**
 * `.status-chip` variant class for a round status — OPEN reads as live, RESOLVED
 * as done, everything else neutral. Shared by `PoolView` and `MatchList` so the
 * chip vocabulary lives in one place.
 */
export function roundStatusChipClass(
  status: RoundStatus | 'CONFIGURING',
): 'is-live' | 'is-done' | 'is-neutral' {
  if (status === 'OPEN') return 'is-live';
  if (status === 'RESOLVED') return 'is-done';
  return 'is-neutral';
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

/**
 * Whether `who` appears in the on-chain registered-address list.
 *
 * Sui addresses can differ in surface form (0x-prefix presence, case,
 * leading-zero padding) between a wallet account and BCS/json output, so both
 * sides are reduced to the canonical 32-byte / 64-hex-char form before the
 * membership check (COR-2 / SEC-2). Uses the official `normalizeSuiAddress`
 * from `@mysten/sui/utils`.
 */
export function isRegistered(pool: PoolState, who: string): boolean {
  const target = normalizeSuiAddress(who);
  return pool.registered.map((addr) => normalizeSuiAddress(addr)).includes(target);
}

/**
 * Build a `PoolState` from an unknown gRPC `json` blob, tolerating both the
 * flattened (gRPC) and nested (JSON-RPC) shapes for every field. Returns a
 * typed "unavailable" result rather than throwing when `json` is null/missing
 * or a field is shaped unexpectedly (COR-1 / IDM-1).
 */
function parsePoolJson(json: Record<string, unknown> | null | undefined): PoolStateResult {
  if (!json || typeof json !== 'object') {
    return { available: false, reason: 'Pool object returned no JSON content' };
  }
  return {
    available: true,
    pool: {
      version: asNumber(json.version),
      totalRounds: asNumber(json.total_rounds),
      state: asNumber(json.state),
      currentRound: asNumber(json.current_round),
      entryFeeMist: asBigInt(json.entry_fee),
      distributionBps: asNumberArray(json.distribution),
      registered: asAddressArray(json.registered),
      participantCount: asNumber(json.participant_count),
      potMist: asBigInt(json.pot),
    },
  };
}

/**
 * Read the deployed demo pool's inline state from chain via the gRPC core API.
 * Reads only top-level fields (entry fee, pot, state, current round,
 * participant count, registered list) — table-backed viewer score requires a
 * devInspect call and is deferred to a later cycle (see integration_notes).
 *
 * Never throws on a missing/odd `json` projection: a read error or empty blob
 * surfaces as `available: false` for the caller to render (COR-1 / IDM-1).
 */
export async function fetchPoolState(client: SuiGrpcClient): Promise<PoolStateResult> {
  let object: { json?: Record<string, unknown> | null };
  try {
    ({ object } = await client.core.getObject({
      objectId: deployment.poolId,
      include: { json: true },
    }));
  } catch (err) {
    const reason = err instanceof Error ? err.message : 'Failed to read pool from chain';
    return { available: false, reason };
  }
  return parsePoolJson(object.json);
}
