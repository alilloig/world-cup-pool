'use client';

import { useCurrentAccount, useCurrentClient } from '@mysten/dapp-kit-react';
import { useEffect, useMemo, useState } from 'react';

import deployment from '@/config/deployment.json';
import { BetForm, type BetDisabledReason } from '@/components/BetForm';
import {
  fetchCompetition,
  fetchViewerBet,
  isWindowClosed,
  type CompetitionInfo,
  type MatchInfo,
} from '@/lib/competition';
import { POOL_STATE, isRegistered, roundStatus, type PoolState } from '@/lib/sui';

type LoadState =
  | { status: 'loading' }
  | { status: 'error'; message: string }
  | { status: 'ready'; competition: CompetitionInfo };

/**
 * Compute the disabled reason for a match's bet control, mirroring the on-chain
 * abort ordering (`betting::place_bet`). `null` ⇒ enabled.
 */
function betDisabledReason(args: {
  connected: boolean;
  registered: boolean;
  hasBet: boolean;
  roundOpen: boolean;
  windowClosed: boolean;
}): BetDisabledReason {
  if (!args.connected) return 'not-connected';
  if (!args.registered) return 'not-registered';
  if (args.hasBet) return 'already-bet';
  if (!args.roundOpen) return 'round-locked';
  if (args.windowClosed) return 'window-closed';
  return null;
}

/**
 * Lists the competition's matches grouped by round, each with its derived round
 * status (`roundStatus`) and a `BetForm` (AC-006/012). Only the OPEN round with
 * an open window exposes an enabled bet control; everything else renders
 * disabled with an explanatory notice. Reads the viewer's existing bets via
 * devInspect so already-bet matches show the pick read-only.
 */
export function MatchList({ pool }: { pool: PoolState }) {
  const client = useCurrentClient();
  const account = useCurrentAccount();
  const [state, setState] = useState<LoadState>({ status: 'loading' });
  // Map of matchIdx -> existing selection (0/1/2) or null when none.
  const [bets, setBets] = useState<Record<number, number | null>>({});
  const [now, setNow] = useState<number>(() => Date.now());

  // Load the competition template once.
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
        if (!cancelled) {
          const message = err instanceof Error ? err.message : 'Failed to read competition';
          setState({ status: 'error', message });
        }
      });
    return () => {
      cancelled = true;
    };
  }, [client]);

  // Re-evaluate the betting window every 15s so controls close on their own.
  useEffect(() => {
    const id = setInterval(() => setNow(Date.now()), 15_000);
    return () => clearInterval(id);
  }, []);

  const registered = useMemo(
    () => (account ? isRegistered(pool, account.address) : false),
    [account, pool],
  );

  // Read the viewer's existing bets for the OPEN round's matches via devInspect.
  useEffect(() => {
    if (state.status !== 'ready' || account === null || !registered) {
      setBets({});
      return;
    }
    if (pool.state !== POOL_STATE.ACTIVE) return;
    let cancelled = false;
    const openMatches = state.competition.matches.filter((m) => m.round === pool.currentRound);
    Promise.all(
      openMatches.map(async (m) => {
        const sel = await fetchViewerBet({
          client,
          packageId: deployment.packageId,
          poolId: deployment.poolId,
          coinType: deployment.pool.coinType,
          who: account.address,
          matchIdx: m.idx,
        });
        // `undefined` (read failure) is treated as "no known bet" — control stays
        // governed by the other rules; on-chain still rejects a true double-bet.
        return [m.idx, sel ?? null] as const;
      }),
    )
      .then((entries) => {
        if (!cancelled) setBets(Object.fromEntries(entries));
      })
      .catch(() => {
        if (!cancelled) setBets({});
      });
    return () => {
      cancelled = true;
    };
  }, [state, account, registered, client, pool.currentRound, pool.state]);

  if (state.status === 'loading') {
    return <p className="muted">Loading competition…</p>;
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
  const connected = account !== null;

  // Group matches by round, preserving round order.
  const matchesByRound = new Map<number, MatchInfo[]>();
  for (const m of competition.matches) {
    const list = matchesByRound.get(m.round) ?? [];
    list.push(m);
    matchesByRound.set(m.round, list);
  }

  return (
    <section className="card">
      <h2>Matches</h2>
      {pool.state === POOL_STATE.CONFIGURING && (
        <p className="muted">
          The pool is still being configured — betting opens once it is activated.
        </p>
      )}
      {competition.rounds.map((round) => {
        const roundMatches = matchesByRound.get(round.idx) ?? [];
        if (roundMatches.length === 0) return null;
        const status = roundStatus(pool.state, pool.currentRound, round.idx);
        const roundOpen = status === 'OPEN';
        const windowClosed = isWindowClosed(competition, round.idx, now);
        return (
          <div key={round.idx} className="round">
            <h3>
              {round.name}{' '}
              <span className="muted">
                · {status}
                {round.knockout ? ' · knockout' : ' · group'}
              </span>
            </h3>
            {roundMatches.map((match) => {
              const existing = bets[match.idx] ?? null;
              const reason = betDisabledReason({
                connected,
                registered,
                hasBet: existing !== null,
                roundOpen,
                windowClosed,
              });
              return (
                <BetForm
                  key={match.idx}
                  competition={competition}
                  match={match}
                  disabledReason={reason}
                  existingSelection={existing}
                />
              );
            })}
          </div>
        );
      })}
    </section>
  );
}
