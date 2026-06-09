'use client';

import { useDAppKit } from '@mysten/dapp-kit-react';
import { useState } from 'react';

import deployment from '@/config/deployment.json';
import { formatMist, type PoolState } from '@/lib/sui';
import { buildActivateTx, buildConfigurePoolTx } from '@/lib/tx';

interface PoolConfigFormProps {
  pool: PoolState;
  /** Called after a successful config/activate so the parent can refresh. */
  onChanged: () => void;
}

type TxState =
  | { status: 'idle' }
  | { status: 'submitting'; what: 'config' | 'activate' }
  | { status: 'error'; message: string }
  | { status: 'success'; digest: string; what: 'config' | 'activate' };

/** SUI (decimal string) → MIST (bigint). Returns null on an invalid amount. */
function suiToMist(input: string): bigint | null {
  const trimmed = input.trim();
  if (!/^\d+(\.\d{1,9})?$/.test(trimmed)) return null;
  const [whole, frac = ''] = trimmed.split('.');
  const fracPadded = (frac + '000000000').slice(0, 9);
  try {
    return BigInt(whole) * 1_000_000_000n + BigInt(fracPadded);
  } catch {
    return null;
  }
}

/** Parse "5000,3000,2000" → number[]; null if any token is not a non-negative int. */
function parseBps(input: string): number[] | null {
  const parts = input
    .split(',')
    .map((s) => s.trim())
    .filter((s) => s !== '');
  if (parts.length === 0) return null;
  const nums = parts.map((p) => (/^\d+$/.test(p) ? Number(p) : NaN));
  if (nums.some((n) => Number.isNaN(n))) return null;
  return nums;
}

/**
 * PoolCap-gated CONFIGURING-phase controls (rendered only by `AdminPanel`, which
 * already verified PoolCap ownership). Sets the entry fee + prize distribution
 * in one PTB, then activates the pool. Mirrors the on-chain guards so the admin
 * sees why a step is blocked rather than hitting a raw abort: distribution must
 * be 1–{@link maxTiers} tiers summing to 10 000 bps, and both edits are only
 * allowed before anyone registers (`ERegistrationStarted`).
 */
export function PoolConfigForm({ pool, onChanged }: PoolConfigFormProps) {
  const dAppKit = useDAppKit();
  const [feeSui, setFeeSui] = useState<string>(() =>
    formatMist(pool.entryFeeMist),
  );
  const [bps, setBps] = useState<string>(() =>
    pool.distributionBps.length > 0 ? pool.distributionBps.join(', ') : '5000, 3000, 2000',
  );
  const [tx, setTx] = useState<TxState>({ status: 'idle' });

  const submitting = tx.status === 'submitting';
  const registrationStarted = pool.participantCount > 0;

  const feeMist = suiToMist(feeSui);
  const parsedBps = parseBps(bps);
  const bpsSum = parsedBps?.reduce((a, b) => a + b, 0) ?? 0;
  const bpsValid =
    parsedBps !== null && parsedBps.length >= 1 && bpsSum === 10000;
  const configValid = feeMist !== null && bpsValid && !registrationStarted;

  // Activation needs a stored, positive-sum distribution already on the pool.
  const hasStoredDistribution =
    pool.distributionBps.length > 0 &&
    pool.distributionBps.reduce((a, b) => a + b, 0) > 0;

  async function run(
    what: 'config' | 'activate',
    build: () => ReturnType<typeof buildActivateTx>,
  ) {
    setTx({ status: 'submitting', what });
    try {
      const result = await dAppKit.signAndExecuteTransaction({
        transaction: build(),
      });
      if (result.FailedTransaction) {
        setTx({
          status: 'error',
          message:
            result.FailedTransaction.status.error?.message ?? 'Transaction failed',
        });
        return;
      }
      setTx({ status: 'success', digest: result.Transaction.digest, what });
      onChanged();
    } catch (err: unknown) {
      setTx({
        status: 'error',
        message: err instanceof Error ? err.message : 'Transaction failed',
      });
    }
  }

  const base = {
    packageId: deployment.packageId,
    poolId: deployment.poolId,
    capId: deployment.poolCap,
    coinType: deployment.pool.coinType,
  };

  return (
    <div className="pool-config">
      <h3>Configure pool</h3>
      {registrationStarted ? (
        <p className="muted">
          Participants have already registered — fee and distribution are locked.
        </p>
      ) : (
        <p className="muted">
          Set the entry fee and prize split, then activate. Editable only before
          the first registration.
        </p>
      )}

      <label className="field">
        <span className="lbl">Entry fee (SUI)</span>
        <input
          type="text"
          inputMode="decimal"
          value={feeSui}
          disabled={submitting || registrationStarted}
          onChange={(e) => setFeeSui(e.target.value)}
        />
        {feeMist === null ? (
          <span className="error">Enter a valid SUI amount (max 9 decimals).</span>
        ) : null}
      </label>

      <label className="field">
        <span className="lbl">Prize distribution (basis points, comma-separated)</span>
        <input
          type="text"
          value={bps}
          disabled={submitting || registrationStarted}
          onChange={(e) => setBps(e.target.value)}
        />
        <span className={bpsValid ? 'muted' : 'error'}>
          {parsedBps === null
            ? 'Enter integers like 5000, 3000, 2000.'
            : `Sum ${bpsSum} / 10000${bpsValid ? ' ✓' : ' — must total 10000'}`}
        </span>
      </label>

      <button
        type="button"
        disabled={!configValid || submitting}
        onClick={() =>
          run('config', () =>
            buildConfigurePoolTx({
              ...base,
              feeMist: feeMist as bigint,
              sharesBps: parsedBps as number[],
            }),
          )
        }
      >
        {submitting && tx.status === 'submitting' && tx.what === 'config'
          ? 'Saving…'
          : 'Save configuration'}
      </button>

      <div className="activate">
        <button
          type="button"
          disabled={!hasStoredDistribution || submitting}
          onClick={() => run('activate', () => buildActivateTx(base))}
        >
          {submitting && tx.status === 'submitting' && tx.what === 'activate'
            ? 'Activating…'
            : 'Activate pool'}
        </button>
        {!hasStoredDistribution ? (
          <p className="muted">
            Save a valid distribution before activating (the pool can&apos;t
            activate with an empty prize split).
          </p>
        ) : (
          <p className="muted">
            Activation opens round 0 for registration and betting — fee and split
            lock afterwards.
          </p>
        )}
      </div>

      {tx.status === 'error' ? (
        <p className="error">Could not complete: {tx.message}</p>
      ) : null}
      {tx.status === 'success' ? (
        <p className="ok">
          {tx.what === 'activate' ? 'Pool activated' : 'Configuration saved'} — tx{' '}
          {tx.digest.slice(0, 10)}…
        </p>
      ) : null}
    </div>
  );
}
