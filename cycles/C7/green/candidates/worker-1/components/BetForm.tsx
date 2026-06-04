'use client';

import { useCurrentAccount, useCurrentClient, useDAppKit } from '@mysten/dapp-kit-react';
import { useEffect, useState } from 'react';

import deployment from '@/config/deployment.json';
import {
  buildPlaceBetTx,
  fetchExistingBet,
  SELECTION_AWAY,
  SELECTION_DRAW,
  SELECTION_HOME,
  type Selection,
} from '@/lib/tx';

type SubmitState =
  | { status: 'idle' }
  | { status: 'submitting' }
  | { status: 'success'; digest: string }
  | { status: 'error'; message: string };

/** Why a bet control is disabled — surfaced as a hint to the viewer. */
export interface BetGate {
  /** Viewer is not a registered participant (mirror `ENotRegistered`). */
  notRegistered: boolean;
  /** Round is not OPEN — Locked or Resolved (mirror `ERoundLocked`). */
  roundNotOpen: boolean;
  /** Betting window has closed (mirror `EWindowClosed`). */
  windowClosed: boolean;
}

const OUTCOME_LABEL: Record<Selection, string> = {
  [SELECTION_HOME]: 'Home',
  [SELECTION_DRAW]: 'Draw',
  [SELECTION_AWAY]: 'Away',
};

/**
 * Per-match bet control (AC-005/006).
 *
 * Renders the legal selections for the match's round kind:
 *  - group match → Home / Draw / Away (1X2),
 *  - knockout match → Home / Away only (Draw never offered → mirrors
 *    `EDrawOnKnockout`).
 *
 * The control is DISABLED when the viewer is unregistered, the round is not
 * OPEN, the window is closed, or the viewer already has a bet on this match
 * (mirrors `ENotRegistered` / `ERoundLocked` / `EWindowClosed` / `EAlreadyBet`).
 */
export function BetForm({
  matchIdx,
  isKnockout,
  gate,
}: {
  matchIdx: number;
  isKnockout: boolean;
  gate: BetGate;
}) {
  const account = useCurrentAccount();
  const client = useCurrentClient();
  const dAppKit = useDAppKit();

  const [submit, setSubmit] = useState<SubmitState>({ status: 'idle' });
  const [existing, setExisting] = useState<{ hasBet: boolean; selection: number | null }>({
    hasBet: false,
    selection: null,
  });
  const [selection, setSelection] = useState<Selection>(SELECTION_HOME);

  // Read whether the viewer already bet on this match (on-chain devInspect).
  useEffect(() => {
    let cancelled = false;
    if (!account) {
      setExisting({ hasBet: false, selection: null });
      return;
    }
    fetchExistingBet(client, {
      packageId: deployment.packageId,
      poolId: deployment.poolId,
      coinType: deployment.pool.coinType,
      who: account.address,
      matchIdx,
    })
      .then((res) => {
        if (!cancelled) setExisting(res);
      })
      .catch(() => {
        if (!cancelled) setExisting({ hasBet: false, selection: null });
      });
    return () => {
      cancelled = true;
    };
  }, [account, client, matchIdx]);

  // Legal selections for this match's round kind.
  const outcomes: Selection[] = isKnockout
    ? [SELECTION_HOME, SELECTION_AWAY]
    : [SELECTION_HOME, SELECTION_DRAW, SELECTION_AWAY];

  // Keep the picked selection legal (never leave DRAW selected on a knockout).
  useEffect(() => {
    if (isKnockout && selection === SELECTION_DRAW) setSelection(SELECTION_HOME);
  }, [isKnockout, selection]);

  const alreadyBet = existing.hasBet;
  const disabled =
    !account ||
    gate.notRegistered ||
    gate.roundNotOpen ||
    gate.windowClosed ||
    alreadyBet ||
    submit.status === 'submitting';

  async function handlePlaceBet() {
    if (disabled) return;
    setSubmit({ status: 'submitting' });
    try {
      const tx = buildPlaceBetTx({
        packageId: deployment.packageId,
        poolId: deployment.poolId,
        competitionId: deployment.competitionId,
        coinType: deployment.pool.coinType,
        matchIdx,
        selection,
      });
      const result = await dAppKit.signAndExecuteTransaction({ transaction: tx });
      if (result.FailedTransaction) {
        const message =
          result.FailedTransaction.status.error?.message ?? 'Bet transaction failed';
        setSubmit({ status: 'error', message });
        return;
      }
      setSubmit({ status: 'success', digest: result.Transaction.digest });
      setExisting({ hasBet: true, selection });
    } catch (err: unknown) {
      const message = err instanceof Error ? err.message : 'Bet failed';
      setSubmit({ status: 'error', message });
    }
  }

  if (alreadyBet) {
    const pick =
      existing.selection !== null && existing.selection in OUTCOME_LABEL
        ? OUTCOME_LABEL[existing.selection as Selection]
        : `#${existing.selection ?? '?'}`;
    return (
      <p className="muted bet-existing">
        Bet placed: <strong>{pick}</strong>
      </p>
    );
  }

  return (
    <div className="bet-form">
      <div className="bet-options" role="radiogroup" aria-label={`Bet on match ${matchIdx}`}>
        {outcomes.map((o) => (
          <label key={o} className={selection === o ? 'selected' : ''}>
            <input
              type="radio"
              name={`bet-${matchIdx}`}
              value={o}
              checked={selection === o}
              disabled={disabled}
              onChange={() => setSelection(o)}
            />
            {OUTCOME_LABEL[o]}
          </label>
        ))}
      </div>

      <button type="button" onClick={handlePlaceBet} disabled={disabled}>
        {submit.status === 'submitting' ? 'Placing…' : 'Place bet'}
      </button>

      {gate.notRegistered && <p className="muted">Register first to bet.</p>}
      {!gate.notRegistered && gate.roundNotOpen && (
        <p className="muted">Round is not open for betting.</p>
      )}
      {!gate.notRegistered && !gate.roundNotOpen && gate.windowClosed && (
        <p className="muted">Betting window has closed.</p>
      )}
      {submit.status === 'success' && (
        <p className="ok">Bet placed. Digest {submit.digest.slice(0, 12)}…</p>
      )}
      {submit.status === 'error' && <p className="error">{submit.message}</p>}
    </div>
  );
}
