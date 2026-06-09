'use client';

import { useCurrentAccount, useDAppKit } from '@mysten/dapp-kit-react';
import { useState } from 'react';

import { PoolConfigForm } from '@/components/PoolConfigForm';
import { ResultsForm } from '@/components/ResultsForm';
import deployment from '@/config/deployment.json';
import { type CompetitionData } from '@/lib/competition';
import { POOL_STATE, type PoolState } from '@/lib/sui';
import { buildConcludeTx } from '@/lib/tx';
import { useCapOwnership } from '@/lib/useCapOwnership';

interface AdminPanelProps {
  pool: PoolState;
  competition: CompetitionData;
  /** Called after any admin action so the parent can refresh state. */
  onChanged: () => void;
}

type SubmitState =
  | { status: 'idle' }
  | { status: 'submitting' }
  | { status: 'error'; message: string }
  | { status: 'success'; digest: string };

/**
 * Admin container (AC — admin flow). Gates on PoolCap ownership: it reads the
 * cap object's owner via the gRPC core API and compares the `AddressOwner`
 * (normalized) to the connected account. The cap-owning account sees the
 * `ResultsForm` + a Conclude button; a non-owner sees nothing (the controls are
 * hidden, not just disabled). If the owner read fails the panel is shown with a
 * caveat — the on-chain `EWrongCap` assert remains the real backstop.
 *
 * Conclude is DISABLED (not merely erroring) unless every round is resolved
 * (`current_round >= total_rounds`) and the pool is still `ACTIVE`, mirroring
 * the on-chain `ENotAllResolved`/`ENotConcluded` aborts.
 */
export function AdminPanel({ pool, competition, onChanged }: AdminPanelProps) {
  const account = useCurrentAccount();
  const dAppKit = useDAppKit();
  const isOwner = useCapOwnership(deployment.poolCap);
  const [submit, setSubmit] = useState<SubmitState>({ status: 'idle' });

  // A non-owner (definitive `false`) sees no admin controls at all.
  if (!account || isOwner === false) return null;

  const allResolved = pool.currentRound >= pool.totalRounds;
  const poolActive = pool.state === POOL_STATE.ACTIVE;
  const submitting = submit.status === 'submitting';
  const canConclude = allResolved && poolActive && !submitting;

  let concludeHint: string | null = null;
  if (!poolActive && pool.state === POOL_STATE.CONFIGURING)
    concludeHint = 'The pool is not active yet.';
  else if (!poolActive && pool.state === POOL_STATE.CONCLUDED)
    concludeHint = 'This pool has already concluded.';
  else if (!allResolved)
    concludeHint = 'Conclude unlocks once every round is resolved.';

  async function handleConclude() {
    if (!canConclude) return;
    setSubmit({ status: 'submitting' });
    try {
      const tx = buildConcludeTx({
        packageId: deployment.packageId,
        poolId: deployment.poolId,
        capId: deployment.poolCap,
        coinType: deployment.pool.coinType,
      });
      const result = await dAppKit.signAndExecuteTransaction({ transaction: tx });
      if (result.FailedTransaction) {
        const message =
          result.FailedTransaction.status.error?.message ??
          'Conclude transaction failed';
        setSubmit({ status: 'error', message });
        return;
      }
      setSubmit({ status: 'success', digest: result.Transaction.digest });
      onChanged();
    } catch (err: unknown) {
      const message = err instanceof Error ? err.message : 'Could not conclude';
      setSubmit({ status: 'error', message });
    }
  }

  const configuring = pool.state === POOL_STATE.CONFIGURING;

  return (
    <section className="card">
      <h2>Pool admin</h2>
      <p className="eyebrow">PoolCap holder</p>
      {isOwner === undefined ? (
        <p className="muted">Checking PoolCap ownership…</p>
      ) : isOwner === null ? (
        <p className="muted">
          Could not confirm PoolCap ownership — actions will fail unless this
          wallet holds the cap (on-chain <code>EWrongCap</code>).
        </p>
      ) : null}

      {configuring ? (
        // CONFIGURING phase: fee / distribution / activate.
        <PoolConfigForm pool={pool} onChanged={onChanged} />
      ) : (
        // ACTIVE / CONCLUDED phase: submit results + conclude.
        <>
          <ResultsForm
            key={pool.currentRound}
            pool={pool}
            competition={competition}
            onSubmitted={onChanged}
          />

          <div className="conclude">
            <h3>Conclude pool</h3>
            <button type="button" onClick={handleConclude} disabled={!canConclude}>
              {submitting ? 'Concluding…' : 'Conclude'}
            </button>
            {concludeHint ? <p className="muted">{concludeHint}</p> : null}
            {submit.status === 'error' ? (
              <p className="error">Could not conclude: {submit.message}</p>
            ) : null}
            {submit.status === 'success' ? (
              <p className="ok">Pool concluded — tx {submit.digest.slice(0, 10)}…</p>
            ) : null}
          </div>
        </>
      )}
    </section>
  );
}
