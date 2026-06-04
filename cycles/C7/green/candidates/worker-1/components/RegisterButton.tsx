'use client';

import { useCurrentAccount, useDAppKit } from '@mysten/dapp-kit-react';
import { useState } from 'react';

import deployment from '@/config/deployment.json';
import { buildRegisterTx } from '@/lib/tx';
import { formatMist, isRegistered, POOL_STATE, type PoolState } from '@/lib/sui';

type SubmitState =
  | { status: 'idle' }
  | { status: 'submitting' }
  | { status: 'success'; digest: string }
  | { status: 'error'; message: string };

/**
 * Pay the entry fee and register the connected account into the pool (AC-004).
 *
 * The control is DISABLED (not merely error-on-submit) when:
 *  - no wallet is connected, or
 *  - the viewer is already registered (`isRegistered`), or
 *  - the pool is not Active (Configuring/Concluded).
 *
 * On submit it splits EXACTLY `entryFeeMist` off the gas coin and calls
 * `pool::register<T>` via `useDAppKit().signAndExecuteTransaction`.
 */
export function RegisterButton({
  pool,
  onRegistered,
}: {
  pool: PoolState;
  onRegistered?: () => void;
}) {
  const account = useCurrentAccount();
  const dAppKit = useDAppKit();
  const [submit, setSubmit] = useState<SubmitState>({ status: 'idle' });

  const alreadyRegistered = account ? isRegistered(pool, account.address) : false;
  const poolActive = pool.state === POOL_STATE.ACTIVE;
  const disabled =
    !account || alreadyRegistered || !poolActive || submit.status === 'submitting';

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
          result.FailedTransaction.status.error?.message ?? 'Registration transaction failed';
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

  let label = `Register · ${formatMist(pool.entryFeeMist)} SUI`;
  if (alreadyRegistered) label = 'Registered ✓';
  else if (submit.status === 'submitting') label = 'Registering…';

  return (
    <div className="register">
      <button type="button" onClick={handleRegister} disabled={disabled}>
        {label}
      </button>

      {!account && <p className="muted">Connect a wallet to register.</p>}
      {account && !poolActive && (
        <p className="muted">Pool is not active yet — registration is closed.</p>
      )}
      {submit.status === 'success' && (
        <p className="ok">Registered. Digest {submit.digest.slice(0, 12)}…</p>
      )}
      {submit.status === 'error' && <p className="error">{submit.message}</p>}
    </div>
  );
}
