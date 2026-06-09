'use client';

import { useCurrentAccount, useCurrentClient } from '@mysten/dapp-kit-react';
import { useCallback, useEffect, useMemo, useState } from 'react';

import { BetForm } from '@/components/BetForm';
import {
  type CompetitionData,
  type CompetitionMatch,
  earliestKickoffMs,
  roundIsKnockout,
  roundName,
} from '@/lib/competition';
import {
  POOL_STATE,
  isRegistered,
  roundStatus,
  roundStatusChipClass,
  roundStatusLabel,
  type PoolState,
} from '@/lib/sui';
import {
  fetchExistingBets,
  fetchResolvedSlots,
  type ExistingBet,
  type ResolvedSlot,
  type Selection,
  WINDOW_CLOSE_LEAD_MS,
} from '@/lib/tx';
import { canBetOnRound } from '@/lib/visibility';

interface MatchListProps {
  pool: PoolState;
  /** Loaded competition (fetched once by the parent — avoids a duplicate read). */
  competition: CompetitionData;
}

/**
 * Whether a round's betting window has closed, mirroring the on-chain guard
 * `now + WINDOW_CLOSE_LEAD_MS < first_kickoff` (`EWindowClosed`): the window is
 * CLOSED once `now + WINDOW_CLOSE_LEAD_MS >= first_kickoff`. A round with no
 * scheduled matches (no kickoff) is treated as not-yet-open → closed.
 */
function windowClosed(
  competition: CompetitionData,
  roundIdx: number,
  nowMs: number,
): boolean {
  const earliest = earliestKickoffMs(competition, roundIdx);
  if (earliest === null) return true;
  return BigInt(nowMs) + BigInt(WINDOW_CLOSE_LEAD_MS) >= earliest;
}

/** Group match indices by their round index, preserving competition order. */
function groupByRound(competition: CompetitionData): Map<number, CompetitionMatch[]> {
  const groups = new Map<number, CompetitionMatch[]>();
  for (const m of competition.matches) {
    const list = groups.get(m.round);
    if (list) list.push(m);
    else groups.set(m.round, [m]);
  }
  return groups;
}

/** Compact kickoff label (e.g. "Jun 11 · 18:00") — empty when unscheduled. */
function formatKickoff(ms: bigint): string {
  const n = Number(ms);
  if (!Number.isFinite(n) || n <= 0) return '';
  const d = new Date(n);
  const date = d.toLocaleDateString(undefined, { month: 'short', day: 'numeric' });
  const time = d.toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' });
  return `${date} · ${time}`;
}

/**
 * Match list with progressive disclosure (AC-006/012). Only the focus round (the
 * current/open round, clamped) is expanded; the rest collapse to a compact,
 * click-to-expand summary so a 100-match tournament isn't a flat wall. Bet
 * controls render ONLY where betting is actually possible for the connected,
 * registered viewer on the open round (or read-only when they've already bet);
 * spectators and non-bettable rounds show read-only match lines plus a single
 * top-of-card call-to-action — nothing is shown disabled "just in case".
 */
export function MatchList({ pool, competition }: MatchListProps) {
  const client = useCurrentClient();
  const account = useCurrentAccount();
  // Viewer's existing bets (matchIdx -> ExistingBet) for the open round, seeded
  // from chain + updated locally on each successful submit.
  const [bets, setBets] = useState<Map<number, ExistingBet>>(new Map());
  // A monotonically-updated "now" so window-close transitions re-render.
  const [nowMs, setNowMs] = useState<number>(() => Date.now());
  // Knockout matchups resolved from `pool.slots` (matchIdx -> team indices).
  const [resolvedSlots, setResolvedSlots] = useState<Map<number, ResolvedSlot>>(
    new Map(),
  );

  const registered = account ? isRegistered(pool, account.address) : false;
  const poolActive = pool.state === POOL_STATE.ACTIVE;

  const grouped = useMemo(() => groupByRound(competition), [competition]);
  const roundIdxs = useMemo(
    () => [...grouped.keys()].sort((a, b) => a - b),
    [grouped],
  );
  // The round to expand by default: the current/open round, clamped into range
  // (CONFIGURING → first round; CONCLUDED → last round; ACTIVE → open round).
  const lastRoundIdx = roundIdxs.length ? roundIdxs[roundIdxs.length - 1] : 0;
  const focusRound = Math.min(pool.currentRound, lastRoundIdx);

  // Which rounds are expanded. Defaults to the focus round; refocuses when the
  // pool advances a round, while leaving manual toggles alone in between.
  const [expanded, setExpanded] = useState<Set<number>>(
    () => new Set([focusRound]),
  );
  useEffect(() => {
    setExpanded(new Set([focusRound]));
  }, [focusRound]);

  const toggleRound = useCallback((roundIdx: number) => {
    setExpanded((prev) => {
      const next = new Set(prev);
      if (next.has(roundIdx)) next.delete(roundIdx);
      else next.add(roundIdx);
      return next;
    });
  }, []);

  // Tick the clock so window-close transitions stay live without a manual reload.
  useEffect(() => {
    const id = setInterval(() => setNowMs(Date.now()), 15_000);
    return () => clearInterval(id);
  }, []);

  // Open-round match indices — the only ones whose existing bets matter.
  const openMatchIdxs = useMemo(() => {
    return competition.matches
      .filter((m) => m.round === pool.currentRound)
      .map((m) => m.index);
  }, [competition, pool.currentRound]);

  // Seed existing bets for the open round from chain (graceful on failure).
  useEffect(() => {
    if (!account || !registered || openMatchIdxs.length === 0) {
      setBets(new Map());
      return;
    }
    let cancelled = false;
    fetchExistingBets(client, account.address, openMatchIdxs)
      .then((map) => {
        if (!cancelled) setBets(map);
      })
      .catch(() => {
        if (!cancelled) setBets(new Map());
      });
    return () => {
      cancelled = true;
    };
  }, [client, account, registered, openMatchIdxs]);

  // Knockout matches whose slots could be seeded — only rounds at/before the
  // current one. Later knockout rounds are provably unseeded (their
  // `populated_slot` reads would just abort), so resolving them is wasted RPCs.
  const knockoutMatchIdxs = useMemo(() => {
    return competition.matches
      .filter(
        (m) => roundIsKnockout(competition, m.round) && m.round <= pool.currentRound,
      )
      .map((m) => m.index);
  }, [competition, pool.currentRound]);

  // Resolve seeded knockout matchups from chain; re-run as rounds advance.
  useEffect(() => {
    if (knockoutMatchIdxs.length === 0) {
      setResolvedSlots(new Map());
      return;
    }
    let cancelled = false;
    fetchResolvedSlots(client, knockoutMatchIdxs)
      .then((map) => {
        if (!cancelled) setResolvedSlots(map);
      })
      .catch(() => {
        if (!cancelled) setResolvedSlots(new Map());
      });
    return () => {
      cancelled = true;
    };
  }, [client, knockoutMatchIdxs, pool.currentRound]);

  const handleBetPlaced = useCallback((matchIdx: number, selection: Selection) => {
    setBets((prev) => {
      const next = new Map(prev);
      next.set(matchIdx, { matchIdx, hasBet: true, selection });
      return next;
    });
  }, []);

  if (roundIdxs.length === 0) {
    return (
      <section className="card">
        <h2>Matches</h2>
        <p className="muted">This competition has no scheduled matches yet.</p>
      </section>
    );
  }

  // A single call-to-action instead of a disabled control on every match —
  // shown only while registration-to-bet is actually possible (pool ACTIVE).
  const showBetCta = poolActive && !registered;
  const ctaText = !account
    ? 'Connect your wallet and register in the pool to place bets.'
    : 'Register in the pool to place bets.';

  return (
    <section className="card">
      <h2>Matches</h2>
      {showBetCta ? <p className="cta">{ctaText}</p> : null}

      {roundIdxs.map((roundIdx) => {
        const status = roundStatus(pool.state, pool.currentRound, roundIdx);
        const knockout = roundIsKnockout(competition, roundIdx);
        const closed = windowClosed(competition, roundIdx, nowMs);
        const matches = grouped.get(roundIdx) ?? [];
        const isExpanded = expanded.has(roundIdx);
        const canBet = canBetOnRound({
          poolActive,
          registered,
          roundStatus: status,
          windowClosed: closed,
        });
        // Surface the closed-window reason once per round (for the participant on
        // the open round) rather than repeating it under every match.
        const windowClosedNote =
          status === 'OPEN' && poolActive && registered && closed;

        return (
          <div key={roundIdx} className="round">
            <button
              type="button"
              className="round-toggle"
              aria-expanded={isExpanded}
              onClick={() => toggleRound(roundIdx)}
            >
              <span className="round-toggle-label">
                {roundName(competition, roundIdx)}
                <span className={`status-chip ${roundStatusChipClass(status)}`}>
                  {roundStatusLabel(status)}
                </span>
                {knockout ? <span className="muted">knockout</span> : null}
                <span className="muted">
                  · {matches.length} {matches.length === 1 ? 'match' : 'matches'}
                </span>
              </span>
              <span className={`chevron ${isExpanded ? 'open' : ''}`} aria-hidden>
                ▸
              </span>
            </button>

            {isExpanded ? (
              <>
                {windowClosedNote ? (
                  <p className="muted">
                    The betting window for this round has closed.
                  </p>
                ) : null}
                <ul className="match-list">
                  {matches.map((m) => {
                    const existing = bets.get(m.index);
                    const hasBet = existing?.hasBet ?? false;
                    // For knockout matches the real teams live in the pool's
                    // seeded slots; fall back to competition names (→ "TBD").
                    const resolved = resolvedSlots.get(m.index);
                    const homeName =
                      resolved !== undefined
                        ? competition.teamNames[resolved.home] ?? m.homeName
                        : m.homeName;
                    const awayName =
                      resolved !== undefined
                        ? competition.teamNames[resolved.away] ?? m.awayName
                        : m.awayName;
                    // Render a bet control only where it's meaningful: the
                    // viewer can bet now, or has already bet (read-only pick).
                    const showBet = canBet || hasBet;
                    const kickoff = formatKickoff(m.kickoffMs);
                    return (
                      <li key={m.index} className="match">
                        <div className="match-head">
                          <div className="match-teams">
                            <span className="team">{homeName || 'TBD'}</span>
                            <span className="vs">vs</span>
                            <span className="team">{awayName || 'TBD'}</span>
                          </div>
                          <span className="match-meta">
                            {kickoff ? <span>{kickoff}</span> : null}
                            <span className="muted">#{m.index}</span>
                          </span>
                        </div>
                        {showBet ? (
                          <BetForm
                            matchIdx={m.index}
                            knockout={knockout}
                            disabledReason={hasBet ? 'already-bet' : null}
                            existingSelection={existing?.selection ?? null}
                            homeName={homeName}
                            awayName={awayName}
                            onBetPlaced={handleBetPlaced}
                          />
                        ) : null}
                      </li>
                    );
                  })}
                </ul>
              </>
            ) : null}
          </div>
        );
      })}
    </section>
  );
}
