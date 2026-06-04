'use client';

import { useCurrentAccount, useCurrentClient } from '@mysten/dapp-kit-react';
import { useCallback, useEffect, useState } from 'react';

import { MatchList } from '@/components/MatchList';
import { RegisterButton } from '@/components/RegisterButton';
import deployment from '@/config/deployment.json';
import {
  currentRoundStatus,
  fetchPoolState,
  formatMist,
  isRegistered,
  POOL_STATE,
  stateLabel,
  type PoolState,
} from '@/lib/sui';
import { fetchViewerScore } from '@/lib/tx';

type LoadState =
  | { status: 'loading' }
  | { status: 'error'; message: string }
  | { status: 'ready'; pool: PoolState };

const roundStatusLabel: Record<string, string> = {
  CONFIGURING: 'Not started (pool is being configured)',
  LOCKED: 'Locked',
  OPEN: 'Open',
  RESOLVED: 'Resolved',
};

/** Render the basis-point prize split as a human percentage string (50% / 30% / 20%). */
function formatDistribution(bps: number[]): string {
  if (bps.length === 0) return '—';
  return bps.map((b) => `${b / 100}%`).join(' / ');
}

export function PoolView() {
  const client = useCurrentClient();
  const account = useCurrentAccount();
  const [state, setState] = useState<LoadState>({ status: 'loading' });
  const [score, setScore] = useState<bigint | null>(null);
  const [scoreLoaded, setScoreLoaded] = useState(false);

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

  // Viewer per-participant score via devInspect of `pool::score_of<T>` (AC-012).
  // Degrades gracefully: a read failure leaves `score` null → rendered as "—".
  useEffect(() => {
    let cancelled = false;
    setScore(null);
    setScoreLoaded(false);
    if (!account) return;
    fetchViewerScore(client, {
      packageId: deployment.packageId,
      poolId: deployment.poolId,
      coinType: deployment.pool.coinType,
      who: account.address,
    })
      .then((s) => {
        if (cancelled) return;
        setScore(s);
        setScoreLoaded(true);
      })
      .catch(() => {
        if (!cancelled) setScoreLoaded(true);
      });
    return () => {
      cancelled = true;
    };
  }, [account, client]);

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
  const registered = account ? isRegistered(pool, account.address) : false;
  const configuring = pool.state === POOL_STATE.CONFIGURING;

  return (
    <>
      <section className="card">
        <h2>Demo Pool</h2>
        <dl className="grid">
          <dt>Lifecycle</dt>
          <dd>{stateLabel(pool.state)}</dd>

          <dt>Round status</dt>
          <dd>{roundStatusLabel[status] ?? status}</dd>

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
          <p>
            {registered ? (
              <span className="ok">Registered in this pool.</span>
            ) : (
              <span className="muted">Connected, not registered yet.</span>
            )}{' '}
            {registered && (
              <span className="muted">
                Score:{' '}
                {score !== null ? score.toString() : scoreLoaded ? 'unavailable' : '—'}
              </span>
            )}
          </p>
        ) : (
          <p className="muted">Connect a wallet to see your registration status.</p>
        )}

        {configuring && (
          <p className="muted">
            Pool is still being configured — registration and betting are disabled until it is
            activated.
          </p>
        )}

        <RegisterButton pool={pool} onRegistered={loadPool} />

        <p className="footnote muted">
          Pool {deployment.poolId.slice(0, 10)}… · package {deployment.packageId.slice(0, 10)}… ·
          network {deployment.network}
        </p>
      </section>

      <MatchList pool={pool} />
    </>
  );
}
