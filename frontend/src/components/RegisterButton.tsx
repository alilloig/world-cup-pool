'use client';

import { useCurrentAccount, useDAppKit } from '@mysten/dapp-kit-react';
import { useState } from 'react';

import deployment from '@/config/deployment.json';
import { POOL_STATE, formatMist, isRegistered, type PoolState } from '@/lib/sui';
import { buildRegisterTx } from '@/lib/tx';

interface RegisterButtonProps {
  pool: PoolState;
  /** Called after a successful registration so the parent can refresh state. */
  onRegistered?: () => void;
}

type SubmitState =
  | { status: 'idle' }
  | { status: 'submitting' }
  | { status: 'error'; message: string }
  | { status: 'success'; digest: string };

/**
 * AC-004 register control. Pays EXACTLY the entry fee by splitting it off the
 * gas coin (`buildRegisterTx`). The button is DISABLED (not merely erroring on
 * submit) when:
 *  - no wallet is connected (`useCurrentAccount()` is null),
 *  - the viewer is already registered (`isRegistered`), or
 *  - the pool is not Active (Configuring / Concluded).
 */
export function RegisterButton({ pool, onRegistered }: RegisterButtonProps) {
  const account = useCurrentAccount();
  const dAppKit = useDAppKit();
  const [submit, setSubmit] = useState<SubmitState>({ status: 'idle' });

  const connected = account !== null;
  const alreadyRegistered = connected ? isRegistered(pool, account.address) : false;
  const poolActive = pool.state === POOL_STATE.ACTIVE;
  const submitting = submit.status === 'submitting';

  const disabled = !connected || alreadyRegistered || !poolActive || submitting;

  async function handleRegister() {
    if (disabled) return;
    setSubmit({ status: 'submitting' });
    try {
      const tx = buildRegisterTx({
        packageId: deployment.packageId,
        poolId: deployment.poolId,
        coinType: deployment.pool.coinType,
        entryFeeMist: pool.entryFeeMist,
      });
      const result = await dAppKit.signAndExecuteTransaction({ transaction: tx });
      if (result.FailedTransaction) {
        const message =
          result.FailedTransaction.status.error?.message ??
          'Registration transaction failed';
        setSubmit({ status: 'error', message });
        return;
      }
      setSubmit({ status: 'success', digest: result.Transaction.digest });
      onRegistered?.();
    } catch (err: unknown) {
      const message = err instanceof Error ? err.message : 'Registration failed';
      setSubmit({ status: 'error', message });
    }
  }

  // Explain to the user why the control is disabled (parity with on-chain aborts).
  let hint: string | null = null;
  if (!connected) hint = 'Connect a wallet to register.';
  else if (alreadyRegistered) hint = 'You are already registered in this pool.';
  else if (pool.state === POOL_STATE.CONFIGURING)
    hint = 'Registration opens once the pool is activated.';
  else if (pool.state === POOL_STATE.CONCLUDED) hint = 'This pool has concluded.';

  const label = alreadyRegistered
    ? 'Registered'
    : submitting
      ? 'Registering…'
      : `Register · ${formatMist(pool.entryFeeMist)} SUI`;

  return (
    <div className="register">
      <button type="button" onClick={handleRegister} disabled={disabled}>
        {label}
      </button>
      {hint ? <p className="muted">{hint}</p> : null}
      {submit.status === 'error' ? (
        <p className="error">Could not register: {submit.message}</p>
      ) : null}
      {submit.status === 'success' ? (
        <p className="ok">Registered — tx {submit.digest.slice(0, 10)}…</p>
      ) : null}
    </div>
  );
}
