import type { SuiGrpcClient } from '@mysten/sui/grpc';

import deployment from '@/config/deployment.json';

/**
 * A single match as surfaced by the frozen Competition's gRPC `json` projection
 * (sources/competition.move `Match`). Team slots are indices into the teams
 * vector; `NO_TEAM` (0xFFFF…) marks an unpopulated knockout slot.
 */
export interface CompetitionMatch {
  /** Index into the `matches` vector (its position). */
  idx: number;
  /** Index into the `rounds` vector this match belongs to. */
  round: number;
  /** Home team slot index, or null when unpopulated (NO_TEAM). */
  homeSlot: number | null;
  /** Away team slot index, or null when unpopulated (NO_TEAM). */
  awaySlot: number | null;
  /** Kickoff timestamp in epoch milliseconds. */
  kickoffMs: bigint;
}

/** An ordered round of the competition (sources/competition.move `Round`). */
export interface CompetitionRound {
  idx: number;
  name: string;
  knockout: boolean;
}

/** Parsed inline state of the frozen `Competition` template. */
export interface CompetitionState {
  rounds: CompetitionRound[];
  matches: CompetitionMatch[];
  teamNames: string[];
}

export type CompetitionResult =
  | { available: true; competition: CompetitionState }
  | { available: false; reason: string };

/** Sentinel for an unpopulated team slot (sources/competition.move NO_TEAM). */
const NO_TEAM = 0xffff_ffff_ffff_ffffn;

/**
 * Coerce a value that may be a bare number/string OR a single-field wrapper
 * (`{ value: ... }`) into a bigint, tolerating the flattened (gRPC) vs nested
 * (JSON-RPC) `json` shapes — same discipline as `sui.ts` (COR-1 / IDM-1).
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

function asNumber(v: unknown): number {
  const n = Number(asBigInt(v));
  return Number.isFinite(n) ? n : 0;
}

function asBool(v: unknown): boolean {
  if (typeof v === 'boolean') return v;
  if (typeof v === 'string') return v.trim().toLowerCase() === 'true';
  if (typeof v === 'number') return v !== 0;
  if (v && typeof v === 'object') {
    const wrapped = (v as Record<string, unknown>).value;
    if (wrapped !== undefined && wrapped !== v) return asBool(wrapped);
  }
  return false;
}

/** Coerce a `vector<u8>` (name) — possibly base64/byte-array/string — to text. */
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
    const inner = (v as Record<string, unknown>).name ?? (v as Record<string, unknown>).value;
    if (inner !== undefined && inner !== v) return asName(inner);
  }
  return '';
}

function asArray(v: unknown): unknown[] {
  return Array.isArray(v) ? v : [];
}

function slotOrNull(v: unknown): number | null {
  const b = asBigInt(v);
  if (b === NO_TEAM) return null;
  return Number(b);
}

/**
 * Build a `CompetitionState` from an unknown gRPC `json` blob, tolerating both
 * the flattened (gRPC) and nested (JSON-RPC) shapes. Returns a typed
 * "unavailable" result rather than throwing on a missing/odd projection.
 */
function parseCompetitionJson(
  json: Record<string, unknown> | null | undefined,
): CompetitionResult {
  if (!json || typeof json !== 'object') {
    return { available: false, reason: 'Competition object returned no JSON content' };
  }

  const rounds: CompetitionRound[] = asArray(json.rounds).map((r, idx) => {
    const o = (r ?? {}) as Record<string, unknown>;
    return { idx, name: asName(o.name), knockout: asBool(o.knockout) };
  });

  const matches: CompetitionMatch[] = asArray(json.matches).map((m, idx) => {
    const o = (m ?? {}) as Record<string, unknown>;
    return {
      idx,
      round: asNumber(o.round),
      homeSlot: slotOrNull(o.home_slot),
      awaySlot: slotOrNull(o.away_slot),
      kickoffMs: asBigInt(o.kickoff_ms),
    };
  });

  const teamNames: string[] = asArray(json.teams).map((t) => {
    const o = (t ?? {}) as Record<string, unknown>;
    return asName(o.name);
  });

  return { available: true, competition: { rounds, matches, teamNames } };
}

/**
 * Read the deployed frozen Competition's inline state (rounds/matches/teams)
 * from chain via the gRPC core API. Never throws on a missing/odd `json`
 * projection — surfaces `available: false` for the caller to render.
 */
export async function fetchCompetitionState(
  client: SuiGrpcClient,
): Promise<CompetitionResult> {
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

/**
 * Whether a round is knockout. Prefers the chain-read `knockout` flag; falls
 * back to the deployment.json shortcut (everything except round 0 / "Group" is
 * knockout) when the round is absent from the parsed state.
 */
export function roundIsKnockout(rounds: CompetitionRound[], roundIdx: number): boolean {
  const r = rounds[roundIdx];
  if (r) return r.knockout;
  // Shortcut: deployment.competition.rounds[0] === "Group" is the only non-KO round.
  const names = deployment.competition.rounds;
  return roundIdx > 0 && roundIdx < names.length;
}

/** Human label for a round (chain name → deployment shortcut → index). */
export function roundLabel(rounds: CompetitionRound[], roundIdx: number): string {
  const r = rounds[roundIdx];
  if (r && r.name) return r.name;
  return deployment.competition.rounds[roundIdx] ?? `Round ${roundIdx}`;
}

/**
 * Earliest kickoff (ms) among the matches of `roundIdx`. Returns null when the
 * round has no matches with a kickoff. Mirrors `earliest_kickoff_in_round`
 * used by `betting::place_bet`'s window check.
 */
export function earliestKickoffMs(matches: CompetitionMatch[], roundIdx: number): bigint | null {
  let earliest: bigint | null = null;
  for (const m of matches) {
    if (m.round !== roundIdx) continue;
    if (m.kickoffMs <= 0n) continue;
    if (earliest === null || m.kickoffMs < earliest) earliest = m.kickoffMs;
  }
  return earliest;
}
