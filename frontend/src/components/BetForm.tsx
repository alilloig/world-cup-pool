'use client';

import { useDAppKit } from '@mysten/dapp-kit-react';
import { useState } from 'react';

import deployment from '@/config/deployment.json';
import {
  buildPlaceBetTx,
  SELECTION_AWAY,
  SELECTION_DRAW,
  SELECTION_HOME,
  type Selection,
} from '@/lib/tx';

/** Why a bet control is disabled — drives the user-facing hint + a11y. */
export type BetDisabledReason =
  | 'unregistered'
  | 'already-bet'
  | 'round-locked'
  | 'window-closed'
  | 'pool-inactive'
  | null;

export interface BetFormProps {
  matchIdx: number;
  /** Knockout matches are winner-only (no Draw — mirrors `EDrawOnKnockout`). */
  knockout: boolean;
  /** Disabled when non-null; the reason picks the explanatory message. */
  disabledReason: BetDisabledReason;
  /** The viewer's existing pick on this match, if any (shown read-only). */
  existingSelection?: Selection | null;
  /** Called with the chosen selection after a successful on-chain bet. */
  onBetPlaced?: (matchIdx: number, selection: Selection) => void;
}

interface Option {
  value: Selection;
  label: string;
}

const GROUP_OPTIONS: Option[] = [
  { value: SELECTION_HOME, label: 'Home' },
  { value: SELECTION_DRAW, label: 'Draw' },
  { value: SELECTION_AWAY, label: 'Away' },
];

// Knockout: winner-only — Draw is never offered (mirrors EDrawOnKnockout).
const KNOCKOUT_OPTIONS: Option[] = [
  { value: SELECTION_HOME, label: 'Home' },
  { value: SELECTION_AWAY, label: 'Away' },
];

const DISABLED_HINTS: Record<NonNullable<BetDisabledReason>, string> = {
  unregistered: 'Register in the pool to place bets.',
  'already-bet': 'You have already bet on this match.',
  'round-locked': 'This round is not open for betting.',
  'window-closed': 'The betting window for this round has closed.',
  'pool-inactive': 'The pool is not active.',
};

const SELECTION_LABEL: Record<Selection, string> = {
  [SELECTION_HOME]: 'Home',
  [SELECTION_DRAW]: 'Draw',
  [SELECTION_AWAY]: 'Away',
};

type SubmitState =
  | { status: 'idle' }
  | { status: 'submitting' }
  | { status: 'error'; message: string }
  | { status: 'success'; selection: Selection };

/**
 * AC-005/006 per-match bet form. Offers 1X2 for a group match and winner-only
 * for a knockout match; the whole control is disabled (not merely erroring on
 * submit) for any `disabledReason`, mirroring the on-chain aborts
 * `ENotRegistered`/`EAlreadyBet`/`ERoundLocked`/`EWindowClosed`. The chosen
 * outcome is encoded with the `SELECTION_*` sentinels (0/1/2).
 */
export function BetForm({
  matchIdx,
  knockout,
  disabledReason,
  existingSelection,
  onBetPlaced,
}: BetFormProps) {
  const dAppKit = useDAppKit();
  const options = knockout ? KNOCKOUT_OPTIONS : GROUP_OPTIONS;
  const [choice, setChoice] = useState<Selection | null>(null);
  const [submit, setSubmit] = useState<SubmitState>({ status: 'idle' });

  const submitting = submit.status === 'submitting';
  const locked = disabledReason !== null;
  // The submit button needs a chosen, legal option and an unlocked control.
  const canSubmit = !locked && !submitting && choice !== null;

  // Show the existing pick (post-submit local state takes precedence).
  const settledSelection =
    submit.status === 'success' ? submit.selection : (existingSelection ?? null);

  async function handleSubmit() {
    if (!canSubmit || choice === null) return;
    // Defensive: never submit a draw on a knockout match (UI never offers it).
    if (knockout && choice === SELECTION_DRAW) return;
    setSubmit({ status: 'submitting' });
    try {
      const tx = buildPlaceBetTx({
        packageId: deployment.packageId,
        poolId: deployment.poolId,
        competitionId: deployment.competitionId,
        coinType: deployment.pool.coinType,
        matchIdx,
        selection: choice,
      });
      const result = await dAppKit.signAndExecuteTransaction({ transaction: tx });
      if (result.FailedTransaction) {
        const message =
          result.FailedTransaction.status.error?.message ?? 'Bet transaction failed';
        setSubmit({ status: 'error', message });
        return;
      }
      setSubmit({ status: 'success', selection: choice });
      onBetPlaced?.(matchIdx, choice);
    } catch (err: unknown) {
      const message = err instanceof Error ? err.message : 'Could not place bet';
      setSubmit({ status: 'error', message });
    }
  }

  // If the viewer already has a settled pick, render it read-only.
  if (settledSelection !== null) {
    return (
      <div className="betform">
        <span className="ok">Your pick: {SELECTION_LABEL[settledSelection]}</span>
      </div>
    );
  }

  return (
    <div className="betform">
      <div className="bet-options" role="radiogroup" aria-label={`Bet on match ${matchIdx}`}>
        {options.map((opt) => (
          <label key={opt.value} className="bet-option">
            <input
              type="radio"
              name={`bet-${matchIdx}`}
              value={opt.value}
              checked={choice === opt.value}
              disabled={locked || submitting}
              onChange={() => setChoice(opt.value)}
            />
            {opt.label}
          </label>
        ))}
      </div>
      <button type="button" onClick={handleSubmit} disabled={!canSubmit}>
        {submitting ? 'Placing…' : 'Place bet'}
      </button>
      {disabledReason !== null ? (
        <p className="muted">{DISABLED_HINTS[disabledReason]}</p>
      ) : null}
      {submit.status === 'error' ? (
        <p className="error">Could not place bet: {submit.message}</p>
      ) : null}
    </div>
  );
}
