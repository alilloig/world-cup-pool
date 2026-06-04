import type { SuiGrpcClient } from '@mysten/sui/grpc';
import { bcs } from '@mysten/sui/bcs';
import { Transaction } from '@mysten/sui/transactions';

import deployment from '@/config/deployment.json';

import { WINDOW_CLOSE_LEAD_MS } from '@/lib/tx';

/**
 * A single competition match as needed by the betting UI: which round it
 * belongs to, whether that round is knockout (winner-only) and its kickoff
 * timestamp (ms). Mirrors the `Match` struct fields in `competition.move`.
 */
export interface MatchInfo {
  /** Index into the competition's `matches` vector. */
  idx: number;
  /** Round index this match belongs to (`match_round`). */
  round: number;
  /** Home/first team slot index (or `NO_TEAM`). */
  homeSlot: number;
  /** Away/second team slot index (or `NO_TEAM`). */
  awaySlot: number;
  /** Kickoff timestamp in epoch milliseconds. */
  kickoffMs: number;
}

/** A round with its derived knockout flag and human label. */
export interface RoundInfo {
  idx: number;
  name: string;
  knockout: boolean;
}

/** Parsed competition view: ordered rounds + matches + team names. */
export interface CompetitionInfo {
  rounds: RoundInfo[];
  matches: MatchInfo[];
  teams: string[];
}

export type CompetitionResult =
  | { available: true; competition: CompetitionInfo }
  | { available: false; reason: string };

const NO_TEAM = 0xffff_ffff_ffff_ffffn;

/** Coerce a bare/number/string or `{ value }` wrapper into a finite number. */
function asNumber(v: unknown): number {
  if (typeof v === 'number' && Number.isFinite(v)) return Math.trunc(v);
  if (typeof v === 'bigint') return Number(v);
  if (typeof v === 'string' && /^-?\d+$/.test(v.trim())) return Number(v.trim());
  if (v && typeof v === 'object') {
    const wrapped = (v as Record<string, unknown>).value;
    if (wrapped !== undefined && wrapped !== v) return asNumber(wrapped);
  }
  return 0;
}

/** Coerce a value into a bigint, tolerating `{ value }` wrappers. Defaults 0n. */
function asBigInt(v: unknown): bigint {
  if (typeof v === 'bigint') return v;
  if (typeof v === 'number' && Number.isFinite(v)) return BigInt(Math.trunc(v));
  if (typeof v === 'string' && /^-?\d+$/.test(v.trim())) return BigInt(v.trim());
  if (v && typeof v === 'object') {
    const wrapped = (v as Record<string, unknown>).value;
    if (wrapped !== undefined && wrapped !== v) return asBigInt(wrapped);
  }
  return 0n;
}

/** Coerce a `vector<u8>` (name bytes) or already-decoded string into a string. */
function asName(v: unknown): string {
  if (typeof v === 'string') return v;
  if (Array.isArray(v)) {
    try {
      return new TextDecoder().decode(Uint8Array.from(v.map((b) => asNumber(b))));
    } catch {
      return '';
    }
  }
  if (v && typeof v === 'object') {
    const inner = (v as Record<string, unknown>).name;
    if (inner !== undefined) return asName(inner);
  }
  return '';
}

function asBool(v: unknown): boolean {
  if (typeof v === 'boolean') return v;
  if (v && typeof v === 'object') {
    const inner = (v as Record<string, unknown>).value ?? (v as Record<string, unknown>).knockout;
    if (inner !== undefined && inner !== v) return asBool(inner);
  }
  return false;
}

/**
 * Build a `CompetitionInfo` from the gRPC `json` projection of the frozen
 * Competition. Tolerates flattened (gRPC) and nested (JSON-RPC) shapes and the
 * `deployment.json` round-name shortcut, and never throws on an odd shape — the
 * same discipline `sui.ts` uses for the pool projection.
 */
function parseCompetitionJson(json: Record<string, unknown> | null | undefined): CompetitionResult {
  if (!json || typeof json !== 'object') {
    return { available: false, reason: 'Competition object returned no JSON content' };
  }

  // Rounds: prefer on-chain `rounds` (with the per-round `knockout` flag); fall
  // back to the deployment.json round-name list (everything but index 0 is
  // knockout) when the projection omits them.
  const rawRounds = Array.isArray(json.rounds) ? json.rounds : [];
  const rounds: RoundInfo[] =
    rawRounds.length > 0
      ? rawRounds.map((r, idx) => ({
          idx,
          name: asName(r) || deployment.competition.rounds[idx] || `Round ${idx}`,
          knockout: asBool(r),
        }))
      : deployment.competition.rounds.map((name, idx) => ({ idx, name, knockout: idx !== 0 }));

  const rawMatches = Array.isArray(json.matches) ? json.matches : [];
  const matches: MatchInfo[] = rawMatches.map((m, idx) => {
    const obj = (m && typeof m === 'object' ? m : {}) as Record<string, unknown>;
    return {
      idx,
      round: asNumber(obj.round),
      homeSlot: asNumber(obj.home_slot),
      awaySlot: asNumber(obj.away_slot),
      kickoffMs: asNumber(obj.kickoff_ms),
    };
  });

  const rawTeams = Array.isArray(json.teams) ? json.teams : [];
  const teams: string[] = rawTeams.map((t) => asName(t));

  return { available: true, competition: { rounds, matches, teams } };
}

/**
 * Read the frozen Competition's inline state from chain. Never throws on a
 * missing/odd `json` projection — returns `available: false`.
 */
export async function fetchCompetition(client: SuiGrpcClient): Promise<CompetitionResult> {
  let object: { json?: Record<string, unknown> | null };
  try {
    ({ object } = await client.core.getObject({
      objectId: deployment.competitionId,
      include: { json: true },
    }));
  } catch (err) {
    const reason = err instanceof Error ? err.message : 'Failed to read competition from chain';
    return { available: false, reason };
  }
  return parseCompetitionJson(object.json);
}

/** Human label of a team slot (name, or "TBD" when unpopulated). */
export function slotLabel(competition: CompetitionInfo, slot: number): string {
  if (BigInt(slot) === NO_TEAM) return 'TBD';
  return competition.teams[slot] ?? `Team ${slot}`;
}

/** Whether the round of `match` is knockout (winner-only). */
export function isKnockoutMatch(competition: CompetitionInfo, match: MatchInfo): boolean {
  return competition.rounds[match.round]?.knockout ?? match.round !== 0;
}

/**
 * The earliest kickoff (ms) among all matches in `roundIdx`. Mirrors
 * `earliest_kickoff_in_round` in `betting.move`. Returns `null` when the round
 * has no matches (degrade to "no window" rather than crash).
 */
export function earliestKickoffMs(competition: CompetitionInfo, roundIdx: number): number | null {
  let earliest: number | null = null;
  for (const m of competition.matches) {
    if (m.round !== roundIdx) continue;
    if (earliest === null || m.kickoffMs < earliest) earliest = m.kickoffMs;
  }
  return earliest;
}

/**
 * Whether the betting window for `roundIdx` is closed at `now` (ms): the window
 * closes `WINDOW_CLOSE_LEAD_MS` before the earliest kickoff in the round,
 * mirroring `betting::window_close_lead_ms()` and the on-chain assert
 * `now + lead < first_kickoff` (`EWindowClosed`).
 */
export function isWindowClosed(
  competition: CompetitionInfo,
  roundIdx: number,
  now: number,
): boolean {
  const earliest = earliestKickoffMs(competition, roundIdx);
  if (earliest === null) return true;
  return now + WINDOW_CLOSE_LEAD_MS >= earliest;
}

/**
 * The viewer's existing bet on `matchIdx`, read via a devInspect of
 * `pool::has_bet<T>` then `pool::bet_selection<T>` (AC-005, one-bet-per-match).
 * Returns the selection (0/1/2) when a bet exists, `null` when none, or
 * `undefined` on a read failure (caller treats unknown as "no known bet" but
 * may keep the control enabled / show a notice).
 */
export async function fetchViewerBet(args: {
  client: SuiGrpcClient;
  packageId: string;
  poolId: string;
  coinType: string;
  who: string;
  matchIdx: number;
}): Promise<number | null | undefined> {
  const { client, packageId, poolId, coinType, who, matchIdx } = args;
  try {
    const tx = new Transaction();
    tx.moveCall({
      target: `${packageId}::pool::has_bet`,
      typeArguments: [coinType],
      arguments: [tx.object(poolId), tx.pure.address(who), tx.pure.u64(BigInt(matchIdx))],
    });
    tx.moveCall({
      target: `${packageId}::pool::bet_selection`,
      typeArguments: [coinType],
      arguments: [tx.object(poolId), tx.pure.address(who), tx.pure.u64(BigInt(matchIdx))],
    });
    const result = await client.core.simulateTransaction({
      transaction: tx,
      checksEnabled: false,
      include: { commandResults: true },
    });
    const hasBetBcs = result.commandResults?.[0]?.returnValues?.[0]?.bcs;
    if (!hasBetBcs) return undefined;
    const hasBet = bcs.Bool.parse(hasBetBcs);
    if (!hasBet) return null;
    const selBcs = result.commandResults?.[1]?.returnValues?.[0]?.bcs;
    if (!selBcs) return null;
    return bcs.U8.parse(selBcs);
  } catch {
    return undefined;
  }
}
