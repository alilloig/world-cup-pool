import type { SuiGrpcClient } from '@mysten/sui/grpc';

import deployment from '@/config/deployment.json';

/**
 * A single round of the competition (sources/competition.move `Round`). `name`
 * is the human label (e.g. "Group", "Final"); `knockout` decides 1X2 vs
 * winner-only betting (a knockout round forbids a draw — `EDrawOnKnockout`).
 */
export interface CompetitionRound {
  name: string;
  knockout: boolean;
}

/**
 * A single match (sources/competition.move `Match`). Only the fields the UI
 * needs are surfaced: the owning round index, the kickoff timestamp (ms), and
 * the two team-name slots (best-effort — knockout slots may be unresolved).
 */
export interface CompetitionMatch {
  index: number;
  round: number;
  kickoffMs: bigint;
  homeName: string;
  awayName: string;
}

/** Parsed inline projection of the frozen `Competition` object. */
export interface CompetitionData {
  rounds: CompetitionRound[];
  matches: CompetitionMatch[];
  teamNames: string[];
}

export type CompetitionResult =
  | { available: true; competition: CompetitionData }
  | { available: false; reason: string };

/** No-team sentinel for an unresolved knockout slot (sources/competition.move). */
const NO_TEAM = 0xffffffffffffffffn;

/**
 * Coerce a value that may be a bare number/string OR a `{ value: ... }` wrapper
 * into a bigint. Mirrors `sui.ts`'s `asBigInt`; tolerates the
 * flattened-vs-nested gRPC `json` shape and never throws. Defaults to 0n.
 */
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

/** Coerce to a finite number (truncating). Defaults to 0. */
function asNumber(v: unknown): number {
  const n = Number(asBigInt(v));
  return Number.isFinite(n) ? n : 0;
}

/** Coerce to a boolean, tolerating `true`/`"true"`/`1`/`{ value }` shapes. */
function asBool(v: unknown): boolean {
  if (typeof v === 'boolean') return v;
  if (typeof v === 'number') return v !== 0;
  if (typeof v === 'string') {
    const s = v.trim().toLowerCase();
    return s === 'true' || s === '1';
  }
  if (v && typeof v === 'object') {
    const wrapped = (v as Record<string, unknown>).value;
    if (wrapped !== undefined && wrapped !== v) return asBool(wrapped);
  }
  return false;
}

/**
 * Decode a Move `vector<u8>` team name. The gRPC `json` projection may surface
 * it as a UTF-8 string already, as a byte array, or as a base64-ish wrapper —
 * tolerate all and never throw. Returns "" when undecodable.
 */
function decodeName(v: unknown): string {
  if (typeof v === 'string') return v;
  if (Array.isArray(v)) {
    try {
      const bytes = Uint8Array.from(v.map((b) => asNumber(b) & 0xff));
      return new TextDecoder().decode(bytes);
    } catch {
      return '';
    }
  }
  if (v && typeof v === 'object') {
    const inner = (v as Record<string, unknown>).name ?? (v as Record<string, unknown>).value;
    if (inner !== undefined && inner !== v) return decodeName(inner);
  }
  return '';
}

function asRecord(v: unknown): Record<string, unknown> {
  return v && typeof v === 'object' ? (v as Record<string, unknown>) : {};
}

/**
 * Parse the unknown `Competition` `json` blob into typed rounds + matches,
 * tolerating both flattened (gRPC) and nested (JSON-RPC) shapes the way `sui.ts`
 * does. Returns an "unavailable" result rather than throwing on an odd shape.
 */
function parseCompetitionJson(
  json: Record<string, unknown> | null | undefined,
): CompetitionResult {
  if (!json || typeof json !== 'object') {
    return { available: false, reason: 'Competition object returned no JSON content' };
  }

  const rawRounds = Array.isArray(json.rounds) ? json.rounds : [];
  const rounds: CompetitionRound[] = rawRounds.map((r) => {
    const rec = asRecord(r);
    return { name: decodeName(rec.name), knockout: asBool(rec.knockout) };
  });

  const rawTeams = Array.isArray(json.teams)
    ? json.teams
    : Array.isArray(json.team_names)
      ? json.team_names
      : [];
  const teamNames: string[] = rawTeams.map((t) => decodeName(t));

  const slotName = (slot: number): string => {
    if (slot < 0 || slot >= teamNames.length) return '';
    return teamNames[slot] ?? '';
  };

  const rawMatches = Array.isArray(json.matches) ? json.matches : [];
  const matches: CompetitionMatch[] = rawMatches.map((m, index) => {
    const rec = asRecord(m);
    const homeSlotRaw = asBigInt(rec.home_slot);
    const awaySlotRaw = asBigInt(rec.away_slot);
    const homeName =
      homeSlotRaw === NO_TEAM ? '' : slotName(Number(homeSlotRaw));
    const awayName =
      awaySlotRaw === NO_TEAM ? '' : slotName(Number(awaySlotRaw));
    return {
      index,
      round: asNumber(rec.round),
      kickoffMs: asBigInt(rec.kickoff_ms),
      homeName,
      awayName,
    };
  });

  return { available: true, competition: { rounds, matches, teamNames } };
}

/**
 * Read the deployed frozen `Competition` object's inline state from chain via
 * the gRPC core API. Never throws on a missing/odd `json` projection — surfaces
 * `available: false` for the caller to render (same discipline as
 * `fetchPoolState`).
 */
export async function fetchCompetition(
  client: SuiGrpcClient,
): Promise<CompetitionResult> {
  let object: { json?: Record<string, unknown> | null };
  try {
    ({ object } = await client.core.getObject({
      objectId: deployment.competitionId,
      include: { json: true },
    }));
  } catch (err) {
    const reason =
      err instanceof Error ? err.message : 'Failed to read competition from chain';
    return { available: false, reason };
  }
  return parseCompetitionJson(object.json);
}

/** Whether the round at `roundIdx` is a knockout round (winner-only). */
export function roundIsKnockout(
  competition: CompetitionData,
  roundIdx: number,
): boolean {
  return competition.rounds[roundIdx]?.knockout ?? false;
}

/** Human label for a round index (falls back to "Round N"). */
export function roundName(competition: CompetitionData, roundIdx: number): string {
  return competition.rounds[roundIdx]?.name || `Round ${roundIdx}`;
}

/**
 * The earliest kickoff (ms) among all matches in `roundIdx`, mirroring
 * `betting::earliest_kickoff_in_round`. Returns `null` when the round has no
 * matches (so the caller can treat the window as not-yet-determined).
 */
export function earliestKickoffMs(
  competition: CompetitionData,
  roundIdx: number,
): bigint | null {
  let earliest: bigint | null = null;
  for (const m of competition.matches) {
    if (m.round !== roundIdx) continue;
    if (earliest === null || m.kickoffMs < earliest) earliest = m.kickoffMs;
  }
  return earliest;
}
