'use client';

import { useCurrentAccount, useCurrentClient } from '@mysten/dapp-kit-react';
import { useEffect, useMemo, useState } from 'react';

import { BetForm, type BetGate } from '@/components/BetForm';
import {
  earliestKickoffMs,
  fetchCompetitionState,
  roundIsKnockout,
  roundLabel,
  type CompetitionState,
} from '@/lib/competition';
import { isRegistered, roundStatus, type PoolState, type RoundStatus } from '@/lib/sui';
import { WINDOW_CLOSE_LEAD_MS } from '@/lib/tx';

type LoadState =
  | { status: 'loading' }
  | { status: 'error'; message: string }
  | { status: 'ready'; competition: CompetitionState };

const ROUND_STATUS_LABEL: Record<RoundStatus, string> = {
  LOCKED: 'Locked',
  OPEN: 'Open',
  RESOLVED: 'Resolved',
};

function formatKickoff(ms: bigint): string {
  if (ms <= 0n) return 'TBD';
  const n = Number(ms);
  if (!Number.isFinite(n)) return 'TBD';
  return new Date(n).toLocaleString();
}

/**
 * List the competition's matches grouped by round, with each round's status
 * derived from `roundStatus(state, currentRound, roundIdx)` (AC-006/012). Only
 * the OPEN round whose betting window is still open exposes an enabled
 * `BetForm`; every other match's control is disabled with an explanatory hint.
 *
 * The window closes `WINDOW_CLOSE_LEAD_MS` (60s) before the earliest kickoff in
 * the round — mirrors `betting::window_close_lead_ms()` and the on-chain check.
 */
export function MatchList({ pool }: { pool: PoolState }) {
  const client = useCurrentClient();
  const account = useCurrentAccount();
  const [state, setState] = useState<LoadState>({ status: 'loading' });

  // `Date.now()` is re-evaluated each minute so a window that closes while the
  // page is open flips its controls to disabled without a manual refresh.
  const [now, setNow] = useState<number>(() => Date.now());
  useEffect(() => {
    const id = setInterval(() => setNow(Date.now()), 30_000);
    return () => clearInterval(id);
  }, []);

  useEffect(() => {
    let cancelled = false;
    setState({ status: 'loading' });
    fetchCompetitionState(client)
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

  const registered = useMemo(
    () => (account ? isRegistered(pool, account.address) : false),
    [account, pool],
  );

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

  // Group match indices by round, preserving round order.
  const roundsWithMatches = competition.rounds.map((round) => ({
    round,
    matches: competition.matches.filter((m) => m.round === round.idx),
  }));

  return (
    <section className="card matchlist">
      <h2>Matches</h2>
      {roundsWithMatches.length === 0 && (
        <p className="muted">No matches found in the competition template.</p>
      )}

      {roundsWithMatches.map(({ round, matches }) => {
        const status: RoundStatus = roundStatus(pool.state, pool.currentRound, round.idx);
        const knockout = roundIsKnockout(competition.rounds, round.idx);
        const earliest = earliestKickoffMs(competition.matches, round.idx);
        const windowClosed =
          earliest !== null && now >= Number(earliest) - WINDOW_CLOSE_LEAD_MS;

        const gate: BetGate = {
          notRegistered: !registered,
          roundNotOpen: status !== 'OPEN',
          windowClosed,
        };

        return (
          <div key={round.idx} className="round">
            <h3>
              {roundLabel(competition.rounds, round.idx)}{' '}
              <span className="muted">· {ROUND_STATUS_LABEL[status]}</span>
              {knockout && <span className="muted"> · knockout</span>}
            </h3>

            {matches.length === 0 ? (
              <p className="muted">No matches in this round.</p>
            ) : (
              <ul className="matches">
                {matches.map((m) => (
                  <li key={m.idx} className="match">
                    <div className="match-head">
                      <span className="match-idx">Match #{m.idx}</span>
                      <span className="muted">{formatKickoff(m.kickoffMs)}</span>
                    </div>
                    <BetForm matchIdx={m.idx} isKnockout={knockout} gate={gate} />
                  </li>
                ))}
              </ul>
            )}
          </div>
        );
      })}
    </section>
  );
}
