'use client';

import { useCurrentAccount, useCurrentClient } from '@mysten/dapp-kit-react';
import { useCallback, useEffect, useState } from 'react';

import { AdminPanel } from '@/components/AdminPanel';
import { ClaimButton } from '@/components/ClaimButton';
import { MatchList } from '@/components/MatchList';
import { RegisterButton } from '@/components/RegisterButton';
import deployment from '@/config/deployment.json';
import {
  type CompetitionData,
  fetchCompetition,
} from '@/lib/competition';
import {
  currentRoundStatus,
  fetchPoolState,
  formatMist,
  isRegistered,
  roundStatusLabel,
  stateLabel,
  type PoolState,
} from '@/lib/sui';
import { fetchViewerScore } from '@/lib/tx';

type LoadState =
  | { status: 'loading' }
  | { status: 'error'; message: string }
  | { status: 'ready'; pool: PoolState };

/** Render the basis-point prize split as a human percentage string (50% / 30% / 20%). */
function formatDistribution(bps: number[]): string {
  if (bps.length === 0) return '—';
  return bps.map((b) => `${b / 100}%`).join(' / ');
}

export function PoolView() {
  const client = useCurrentClient();
  const account = useCurrentAccount();
  const [state, setState] = useState<LoadState>({ status: 'loading' });
  // Viewer per-participant score, read via devInspect of pool::score_of<T>.
  // `undefined` = not yet read / not applicable; `null` = read failed.
  const [score, setScore] = useState<bigint | null | undefined>(undefined);
  // Competition (rounds + matches), needed by the AdminPanel results form.
  // Read best-effort: a failure leaves the admin/claim sections off without
  // blocking the rest of the pool view.
  const [competition, setCompetition] = useState<CompetitionData | null>(null);

  const loadPool = useCallback(() => {
    let cancelled = false;
    setState({ status: 'loading' });
    fetchPoolState(client)
      .then((result) => {
        if (cancelled) return;
        if (result.available) {
          setState({ status: 'ready', pool: result.pool });
        } else {
          setState({ status: 'error', message: result.reason });
        }
      })
      .catch((err: unknown) => {
        if (!cancelled) {
          const message = err instanceof Error ? err.message : 'Failed to read pool';
          setState({ status: 'error', message });
        }
      });
    return () => {
      cancelled = true;
    };
  }, [client]);

  useEffect(() => loadPool(), [loadPool]);

  // Load the competition once (per client) for the admin results form.
  useEffect(() => {
    let cancelled = false;
    fetchCompetition(client)
      .then((result) => {
        if (cancelled) return;
        setCompetition(result.available ? result.competition : null);
      })
      .catch(() => {
        if (!cancelled) setCompetition(null);
      });
    return () => {
      cancelled = true;
    };
  }, [client]);

  const registered =
    state.status === 'ready' && account
      ? isRegistered(state.pool, account.address)
      : false;

  // Read the viewer's score from chain once registered (degrades gracefully).
  useEffect(() => {
    if (!account || !registered) {
      setScore(undefined);
      return;
    }
    let cancelled = false;
    setScore(undefined);
    fetchViewerScore(client, account.address)
      .then((value) => {
        if (!cancelled) setScore(value);
      })
      .catch(() => {
        if (!cancelled) setScore(null);
      });
    return () => {
      cancelled = true;
    };
  }, [client, account, registered]);

  if (state.status === 'loading') {
    return <p className="muted">Loading pool from chain…</p>;
  }

  if (state.status === 'error') {
    return (
      <div className="card error">
        <strong>Could not read the pool.</strong>
        <p className="muted">{state.message}</p>
      </div>
    );
  }

  const { pool } = state;
  const status = currentRoundStatus(pool);

  return (
    <>
      <section className="card">
        <h2>Demo Pool</h2>
        <dl className="grid">
          <dt>Lifecycle</dt>
          <dd>{stateLabel(pool.state)}</dd>

          <dt>Round status</dt>
          <dd>{roundStatusLabel(status)}</dd>

          <dt>Round</dt>
          <dd>
            {pool.currentRound} / {pool.totalRounds}
          </dd>

          <dt>Entry fee</dt>
          <dd>{formatMist(pool.entryFeeMist)} SUI</dd>

          <dt>Pot</dt>
          <dd>{formatMist(pool.potMist)} SUI</dd>

          <dt>Prize split</dt>
          <dd>{formatDistribution(pool.distributionBps)}</dd>

          <dt>Participants</dt>
          <dd>{pool.participantCount}</dd>
        </dl>

        <h3>Your status</h3>
        {account ? (
          <div>
            <p>
              {registered ? (
                <span className="ok">Registered in this pool.</span>
              ) : (
                <span className="muted">Connected, not registered yet.</span>
              )}
            </p>
            {registered ? (
              <p>
                Your score:{' '}
                {score === undefined ? (
                  <span className="muted">reading…</span>
                ) : score === null ? (
                  <span className="muted">unavailable</span>
                ) : (
                  <span className="ok">{score.toString()}</span>
                )}
              </p>
            ) : null}
            <RegisterButton pool={pool} onRegistered={loadPool} />
          </div>
        ) : (
          <p className="muted">Connect a wallet to see your registration status.</p>
        )}

        <p className="footnote muted">
          Pool {deployment.poolId.slice(0, 10)}… · package {deployment.packageId.slice(0, 10)}…
          · network {deployment.network}
        </p>
      </section>

      <MatchList pool={pool} />

      <ClaimButton pool={pool} onClaimed={loadPool} />

      {competition ? (
        <AdminPanel pool={pool} competition={competition} onChanged={loadPool} />
      ) : null}
    </>
  );
}
