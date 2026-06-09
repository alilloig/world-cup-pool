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
  /** Team names for the home/away picks (sportsbook-style cells). */
  homeName?: string;
  awayName?: string;
  /** Called with the chosen selection after a successful on-chain bet. */
  onBetPlaced?: (matchIdx: number, selection: Selection) => void;
}

/** One sportsbook-style pick cell: a market position (1/X/2) + its outcome. */
interface PickCell {
  value: Selection;
  /** Market position label (1 = home win, X = draw, 2 = away win). */
  market: string;
  /** Outcome name shown big (team name, or "Draw"). */
  name: string;
}

const DISABLED_HINTS: Record<NonNullable<BetDisabledReason>, string> = {
  unregistered: 'Register in the pool to place bets.',
  'already-bet': 'You have already bet on this match.',
  'round-locked': 'This round is not open for betting.',
  'window-closed': 'The betting window for this round has closed.',
  'pool-inactive': 'The pool is not active.',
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
  homeName,
  awayName,
  onBetPlaced,
}: BetFormProps) {
  const dAppKit = useDAppKit();
  const home = homeName || 'Home';
  const away = awayName || 'Away';
  // FanDuel-style 1X2 / winner cells: market position + outcome name.
  const cells: PickCell[] = knockout
    ? [
        { value: SELECTION_HOME, market: '1', name: home },
        { value: SELECTION_AWAY, market: '2', name: away },
      ]
    : [
        { value: SELECTION_HOME, market: '1', name: home },
        { value: SELECTION_DRAW, market: 'X', name: 'Draw' },
        { value: SELECTION_AWAY, market: '2', name: away },
      ];
  const pickName = (sel: Selection): string =>
    sel === SELECTION_HOME ? home : sel === SELECTION_AWAY ? away : 'Draw';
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

  // If the viewer already has a settled pick, render it as a filled cell.
  if (settledSelection !== null) {
    return (
      <div className="betform">
        <div className="picks">
          <span className="pick-cell selected settled">
            <span className="pick-mkt">Your pick</span>
            <span className="pick-name">{pickName(settledSelection)}</span>
          </span>
        </div>
      </div>
    );
  }

  return (
    <div className="betform">
      <div
        className="picks"
        role="radiogroup"
        aria-label={`Pick the result of match ${matchIdx}`}
      >
        {cells.map((c) => (
          <label
            key={c.value}
            className={`pick-cell ${choice === c.value ? 'selected' : ''}`}
          >
            <input
              type="radio"
              className="pick-input"
              name={`bet-${matchIdx}`}
              value={c.value}
              checked={choice === c.value}
              disabled={locked || submitting}
              onChange={() => setChoice(c.value)}
            />
            <span className="pick-mkt">{c.market}</span>
            <span className="pick-name">{c.name}</span>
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
