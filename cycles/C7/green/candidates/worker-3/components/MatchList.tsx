'use client';

import { useCurrentAccount, useCurrentClient } from '@mysten/dapp-kit-react';
import { useCallback, useEffect, useMemo, useState } from 'react';

import { BetForm, type BetDisabledReason } from '@/components/BetForm';
import {
  type CompetitionData,
  type CompetitionMatch,
  earliestKickoffMs,
  fetchCompetition,
  roundIsKnockout,
  roundName,
} from '@/lib/competition';
import { POOL_STATE, isRegistered, roundStatus, type PoolState } from '@/lib/sui';
import {
  fetchExistingBets,
  type ExistingBet,
  type Selection,
  WINDOW_CLOSE_LEAD_MS,
} from '@/lib/tx';

interface MatchListProps {
  pool: PoolState;
}

type LoadState =
  | { status: 'loading' }
  | { status: 'error'; message: string }
  | { status: 'ready'; competition: CompetitionData };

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

const ROUND_STATUS_LABEL: Record<string, string> = {
  LOCKED: 'Locked',
  OPEN: 'Open',
  RESOLVED: 'Resolved',
};

/**
 * AC-006/012 match list: every round labelled with its derived status
 * (`roundStatus`), each match showing a `BetForm`. The bet control is enabled
 * only for the OPEN round, an unexpired window, a registered viewer, and a match
 * the viewer has not yet bet on — every other case renders disabled with a
 * reason (mirroring the on-chain aborts). Reads are best-effort: a competition
 * read failure shows a notice instead of crashing; a bets read failure falls
 * back to locally-tracked post-submit state with the chain guard as backstop.
 */
export function MatchList({ pool }: MatchListProps) {
  const client = useCurrentClient();
  const account = useCurrentAccount();
  const [state, setState] = useState<LoadState>({ status: 'loading' });
  // Viewer's existing bets (matchIdx -> ExistingBet), seeded from chain + updated
  // locally on each successful submit so the control disables immediately.
  const [bets, setBets] = useState<Map<number, ExistingBet>>(new Map());
  // A monotonically-updated "now" so window-close transitions re-render.
  const [nowMs, setNowMs] = useState<number>(() => Date.now());

  const registered = account ? isRegistered(pool, account.address) : false;
  const poolActive = pool.state === POOL_STATE.ACTIVE;

  // Load the competition once (per client).
  useEffect(() => {
    let cancelled = false;
    setState({ status: 'loading' });
    fetchCompetition(client)
      .then((result) => {
        if (cancelled) return;
        if (result.available) setState({ status: 'ready', competition: result.competition });
        else setState({ status: 'error', message: result.reason });
      })
      .catch((err: unknown) => {
        if (cancelled) return;
        const message = err instanceof Error ? err.message : 'Failed to read competition';
        setState({ status: 'error', message });
      });
    return () => {
      cancelled = true;
    };
  }, [client]);

  // Tick the clock so window-close disabling stays live without a manual reload.
  useEffect(() => {
    const id = setInterval(() => setNowMs(Date.now()), 15_000);
    return () => clearInterval(id);
  }, []);

  // Open-round match indices — the only ones whose existing bets matter for the UI.
  const openMatchIdxs = useMemo(() => {
    if (state.status !== 'ready') return [];
    return state.competition.matches
      .filter((m) => m.round === pool.currentRound)
      .map((m) => m.index);
  }, [state, pool.currentRound]);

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

  const handleBetPlaced = useCallback((matchIdx: number, selection: Selection) => {
    setBets((prev) => {
      const next = new Map(prev);
      next.set(matchIdx, { matchIdx, hasBet: true, selection });
      return next;
    });
  }, []);

  if (state.status === 'loading') {
    return <p className="muted">Loading matches from chain…</p>;
  }
  if (state.status === 'error') {
    return (
      <div className="card error">
        <strong>Could not read the competition.</strong>
        <p className="muted">{state.message}</p>
      </div>
    );
  }

  const { competition } = state;
  const grouped = groupByRound(competition);
  const roundIdxs = [...grouped.keys()].sort((a, b) => a - b);

  if (roundIdxs.length === 0) {
    return <p className="muted">This competition has no scheduled matches yet.</p>;
  }

  return (
    <section className="card">
      <h2>Matches</h2>
      {!poolActive ? (
        <p className="muted">
          Betting is unavailable while the pool is{' '}
          {pool.state === POOL_STATE.CONFIGURING ? 'being configured' : 'concluded'}.
        </p>
      ) : !account ? (
        <p className="muted">Connect a wallet to place bets.</p>
      ) : !registered ? (
        <p className="muted">Register in the pool to place bets.</p>
      ) : null}

      {roundIdxs.map((roundIdx) => {
        const status = roundStatus(pool.state, pool.currentRound, roundIdx);
        const knockout = roundIsKnockout(competition, roundIdx);
        const closed = windowClosed(competition, roundIdx, nowMs);
        const matches = grouped.get(roundIdx) ?? [];

        return (
          <div key={roundIdx} className="round">
            <h3>
              {roundName(competition, roundIdx)}{' '}
              <span className="muted">· {ROUND_STATUS_LABEL[status] ?? status}</span>
              {knockout ? <span className="muted"> · knockout</span> : null}
            </h3>
            <ul className="match-list">
              {matches.map((m) => {
                const existing = bets.get(m.index);
                const reason = betDisabledReason({
                  poolActive,
                  connected: account !== null,
                  registered,
                  roundStatus: status,
                  windowClosed: closed,
                  alreadyBet: existing?.hasBet ?? false,
                });
                return (
                  <li key={m.index} className="match">
                    <div className="match-teams">
                      {(m.homeName || 'TBD')} vs {(m.awayName || 'TBD')}
                      <span className="muted"> · match #{m.index}</span>
                    </div>
                    <BetForm
                      matchIdx={m.index}
                      knockout={knockout}
                      disabledReason={reason}
                      existingSelection={existing?.selection ?? null}
                      onBetPlaced={handleBetPlaced}
                    />
                  </li>
                );
              })}
            </ul>
          </div>
        );
      })}
    </section>
  );
}

/**
 * Resolve the single most relevant disabled reason for a match's bet control,
 * in the same precedence the on-chain `place_bet` asserts them: registration →
 * already-bet → round-open → window. Returns `null` when betting is allowed.
 */
function betDisabledReason(args: {
  poolActive: boolean;
  connected: boolean;
  registered: boolean;
  roundStatus: 'LOCKED' | 'OPEN' | 'RESOLVED';
  windowClosed: boolean;
  alreadyBet: boolean;
}): BetDisabledReason {
  if (!args.poolActive) return 'pool-inactive';
  if (!args.connected || !args.registered) return 'unregistered';
  if (args.alreadyBet) return 'already-bet';
  if (args.roundStatus !== 'OPEN') return 'round-locked';
  if (args.windowClosed) return 'window-closed';
  return null;
}
