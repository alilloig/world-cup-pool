'use client';

import { useCurrentAccount, useCurrentClient } from '@mysten/dapp-kit-react';
import { useCallback, useEffect, useState } from 'react';

import { AdminPanel } from '@/components/AdminPanel';
import { BookieAdminPanel } from '@/components/BookieAdminPanel';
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
  POOL_STATE,
  roundStatusLabel,
  stateLabel,
  type PoolState,
  type RoundStatus,
} from '@/lib/sui';
import { fetchViewerScore } from '@/lib/tx';
import { showRegister } from '@/lib/visibility';

type LoadState =
  | { status: 'loading' }
  | { status: 'error'; message: string }
  | { status: 'ready'; pool: PoolState };

/** Render the basis-point prize split as a human percentage string (50% / 30% / 20%). */
function formatDistribution(bps: number[]): string {
  if (bps.length === 0) return '—';
  return bps.map((b) => `${b / 100}%`).join(' / ');
}

/** Status-chip variant for the pool lifecycle (design-system chip component). */
function lifecycleChipClass(state: number): string {
  if (state === POOL_STATE.ACTIVE) return 'is-live';
  if (state === POOL_STATE.CONCLUDED) return 'is-done';
  return 'is-neutral';
}

/** Status-chip variant for the current round status. */
function roundChipClass(status: RoundStatus | 'CONFIGURING'): string {
  if (status === 'OPEN') return 'is-live';
  if (status === 'RESOLVED') return 'is-done';
  return 'is-neutral';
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
        <div className="brand-accent" />
        <dl className="grid">
          <dt>Lifecycle</dt>
          <dd>
            <span className={`status-chip ${lifecycleChipClass(pool.state)}`}>
              {stateLabel(pool.state)}
            </span>
          </dd>

          <dt>Round status</dt>
          <dd>
            <span className={`status-chip ${roundChipClass(status)}`}>
              {roundStatusLabel(status)}
            </span>
          </dd>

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
        {/* Show only what's actionable for this viewer + pool state. */}
        {!account ? (
          <p className="muted">Connect a wallet to join the pool.</p>
        ) : registered ? (
          <div>
            <p>
              <span className="ok">You&apos;re registered in this pool.</span>
            </p>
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
          </div>
        ) : showRegister(pool, true, false) ? (
          <div>
            <p className="muted">Connected — register to join the pool.</p>
            <RegisterButton pool={pool} onRegistered={loadPool} />
          </div>
        ) : pool.state === POOL_STATE.CONFIGURING ? (
          <p className="muted">Registration opens once the pool is activated.</p>
        ) : (
          <p className="muted">This pool has concluded — registration is closed.</p>
        )}

        <p className="footnote muted">
          Pool {deployment.poolId.slice(0, 10)}… · package {deployment.packageId.slice(0, 10)}…
          · network {deployment.network}
        </p>
      </section>

      {competition ? (
        <MatchList pool={pool} competition={competition} />
      ) : (
        <section className="card">
          <h2>Matches</h2>
          <p className="muted">Loading matches from chain…</p>
        </section>
      )}

      {/* Claim only exists once the pool has concluded; it self-hides further
          unless the connected viewer actually has a payout to claim. */}
      {pool.state === POOL_STATE.CONCLUDED ? (
        <ClaimButton pool={pool} onClaimed={loadPool} />
      ) : null}

      {competition ? (
        <AdminPanel pool={pool} competition={competition} onChanged={loadPool} />
      ) : null}

      {/* Tournament admin — self-gates on BookieCap ownership, independent of
          the configured pool/competition load. */}
      <BookieAdminPanel />
    </>
  );
}
