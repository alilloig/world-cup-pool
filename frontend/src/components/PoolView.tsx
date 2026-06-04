'use client';

import { useCurrentAccount, useCurrentClient } from '@mysten/dapp-kit-react';
import { useEffect, useState } from 'react';

import deployment from '@/config/deployment.json';
import {
  currentRoundStatus,
  fetchPoolState,
  formatMist,
  isRegistered,
  stateLabel,
  type PoolState,
} from '@/lib/sui';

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

  useEffect(() => {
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

  return (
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
          )}
          {/* Score is table-backed (scores: Table&lt;address,u64&gt;) and needs a
              devInspect read — wired in a later cycle (C7/C8). */}
        </p>
      ) : (
        <p className="muted">Connect a wallet to see your registration status.</p>
      )}

      <p className="footnote muted">
        Pool {deployment.poolId.slice(0, 10)}… · package {deployment.packageId.slice(0, 10)}… ·
        network {deployment.network}
      </p>
    </section>
  );
}
