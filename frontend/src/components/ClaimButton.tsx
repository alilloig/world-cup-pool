'use client';

import {
  useCurrentAccount,
  useCurrentClient,
  useDAppKit,
} from '@mysten/dapp-kit-react';
import { useEffect, useState } from 'react';

import deployment from '@/config/deployment.json';
import { POOL_STATE, formatMist, type PoolState } from '@/lib/sui';
import { buildClaimTx, fetchClaimInfo, type ClaimInfo } from '@/lib/tx';

interface ClaimButtonProps {
  pool: PoolState;
  /** Called after a successful claim so the parent can refresh state. */
  onClaimed: () => void;
}

type SubmitState =
  | { status: 'idle' }
  | { status: 'submitting' }
  | { status: 'error'; message: string }
  | { status: 'success'; digest: string };

/**
 * AC participant claim control. Reads the viewer's claim eligibility
 * (`fetchClaimInfo` — claimable share, claimed flag, final rank) from chain and
 * disables the Claim button (not merely erroring on submit) when no wallet is
 * connected, the pool is not Concluded, there is nothing claimable, or the
 * viewer has already claimed — mirroring the on-chain aborts `ENotConcluded`
 * /`ENothingToClaim`/`EAlreadyClaimed`. On submit it builds the claim PTB (which
 * transfers the returned `Coin<T>` back to the sender) and refreshes on success.
 */
export function ClaimButton({ pool, onClaimed }: ClaimButtonProps) {
  const client = useCurrentClient();
  const account = useCurrentAccount();
  const dAppKit = useDAppKit();
  // `undefined` = not yet read / not applicable; `null` = read failed.
  const [info, setInfo] = useState<ClaimInfo | null | undefined>(undefined);
  const [submit, setSubmit] = useState<SubmitState>({ status: 'idle' });

  const connected = account !== null;
  const concluded = pool.state === POOL_STATE.CONCLUDED;

  // Read claim eligibility for the connected account when the pool changes.
  useEffect(() => {
    if (!account || !concluded) {
      setInfo(undefined);
      return;
    }
    let cancelled = false;
    setInfo(undefined);
    fetchClaimInfo(client, {
      packageId: deployment.packageId,
      poolId: deployment.poolId,
      coinType: deployment.pool.coinType,
      who: account.address,
    })
      .then((value) => {
        if (!cancelled) setInfo(value);
      })
      .catch(() => {
        if (!cancelled) setInfo(null);
      });
    return () => {
      cancelled = true;
    };
  }, [client, account, concluded, pool]);

  const claimableMist = info ? info.claimableMist : 0n;
  const hasClaimed = info ? info.hasClaimed : false;
  const submitting = submit.status === 'submitting';

  const disabled =
    !connected ||
    !concluded ||
    claimableMist === 0n ||
    hasClaimed ||
    submitting;

  async function handleClaim() {
    if (disabled || !account) return;
    setSubmit({ status: 'submitting' });
    try {
      const tx = buildClaimTx({
        packageId: deployment.packageId,
        poolId: deployment.poolId,
        coinType: deployment.pool.coinType,
        sender: account.address,
      });
      const result = await dAppKit.signAndExecuteTransaction({ transaction: tx });
      if (result.FailedTransaction) {
        const message =
          result.FailedTransaction.status.error?.message ??
          'Claim transaction failed';
        setSubmit({ status: 'error', message });
        return;
      }
      setSubmit({ status: 'success', digest: result.Transaction.digest });
      onClaimed();
    } catch (err: unknown) {
      const message = err instanceof Error ? err.message : 'Could not claim';
      setSubmit({ status: 'error', message });
    }
  }

  // Show the claim section only when it makes sense for this viewer.
  // Pre-conclusion / disconnected: nothing to show (PoolView also gates this).
  if (!connected || !concluded) return null;
  // Still reading eligibility — stay hidden until we know there's a prize.
  if (info === undefined) return null;
  // Read failed — surface a minimal note rather than silently hiding a payout.
  if (info === null) {
    return (
      <section className="card">
        <h3>Claim your prize</h3>
        <p className="muted">
          Could not read your claim from chain — refresh to retry.
        </p>
      </section>
    );
  }
  // No payout record for this viewer → no claim section at all.
  if (info.claimableMist === 0n && !info.hasClaimed) return null;

  const label = hasClaimed
    ? 'Claimed'
    : submitting
      ? 'Claiming…'
      : `Claim · ${formatMist(claimableMist)} SUI`;

  return (
    <section className="card">
      <h3>Claim your prize</h3>
      <dl className="grid">
        <dt>Claimable</dt>
        <dd>{formatMist(info.claimableMist)} SUI</dd>
        {info.rank !== null ? (
          <>
            <dt>Final rank</dt>
            <dd>#{info.rank}</dd>
          </>
        ) : null}
        <dt>Status</dt>
        <dd>{info.hasClaimed ? 'Claimed' : 'Unclaimed'}</dd>
      </dl>
      <button type="button" onClick={handleClaim} disabled={disabled}>
        {label}
      </button>
      {submit.status === 'error' ? (
        <p className="error">Could not claim: {submit.message}</p>
      ) : null}
      {submit.status === 'success' ? (
        <p className="ok">Claimed — tx {submit.digest.slice(0, 10)}…</p>
      ) : null}
    </section>
  );
}
