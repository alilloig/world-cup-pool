'use client';

import { useCurrentAccount, useDAppKit } from '@mysten/dapp-kit-react';
import { useState } from 'react';

import deployment from '@/config/deployment.json';
import { POOL_STATE, formatMist, isRegistered, type PoolState } from '@/lib/sui';
import { buildRegisterTx } from '@/lib/tx';

type TxState =
  | { status: 'idle' }
  | { status: 'pending' }
  | { status: 'success'; digest: string }
  | { status: 'error'; message: string };

/**
 * Register-into-the-pool control (AC-004). Pays EXACTLY the entry fee by
 * splitting it off the gas coin (see `buildRegisterTx`). Disabled when:
 * - no wallet connected, or
 * - the viewer is already registered, or
 * - the pool is not Active (Configuring / Concluded).
 *
 * On success it calls `onRegistered` so the parent can refresh pool state.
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
  const [tx, setTx] = useState<TxState>({ status: 'idle' });

  const connected = account !== null;
  const alreadyRegistered = connected ? isRegistered(pool, account.address) : false;
  const poolActive = pool.state === POOL_STATE.ACTIVE;

  const disabled =
    !connected || alreadyRegistered || !poolActive || tx.status === 'pending';

  async function handleRegister() {
    if (disabled) return;
    setTx({ status: 'pending' });
    try {
      const transaction = buildRegisterTx({
        packageId: deployment.packageId,
        poolId: deployment.poolId,
        coinType: deployment.pool.coinType,
        entryFeeMist: BigInt(deployment.pool.entryFeeMist),
      });
      const result = await dAppKit.signAndExecuteTransaction({ transaction });
      if (result.FailedTransaction) {
        const message =
          result.FailedTransaction.status.error?.message ?? 'Registration transaction failed';
        setTx({ status: 'error', message });
        return;
      }
      setTx({ status: 'success', digest: result.Transaction.digest });
      onRegistered?.();
    } catch (err) {
      const message = err instanceof Error ? err.message : 'Registration failed';
      setTx({ status: 'error', message });
    }
  }

  let label = `Register · ${formatMist(pool.entryFeeMist)} SUI`;
  if (alreadyRegistered) label = 'Registered';
  else if (!connected) label = 'Connect a wallet to register';
  else if (!poolActive) label = 'Registration not open';
  else if (tx.status === 'pending') label = 'Registering…';

  return (
    <div className="register">
      <button type="button" onClick={handleRegister} disabled={disabled}>
        {label}
      </button>
      {tx.status === 'success' && (
        <p className="ok">Registered! Tx {tx.digest.slice(0, 10)}…</p>
      )}
      {tx.status === 'error' && (
        <p className="error">{tx.message}</p>
      )}
    </div>
  );
}
