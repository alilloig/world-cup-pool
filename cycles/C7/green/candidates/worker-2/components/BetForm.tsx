'use client';

import { useCurrentAccount, useDAppKit } from '@mysten/dapp-kit-react';
import { useState } from 'react';

import deployment from '@/config/deployment.json';
import { isKnockoutMatch, slotLabel, type CompetitionInfo, type MatchInfo } from '@/lib/competition';
import {
  SELECTION_AWAY,
  SELECTION_DRAW,
  SELECTION_HOME,
  buildPlaceBetTx,
  type Selection,
} from '@/lib/tx';

type TxState =
  | { status: 'idle' }
  | { status: 'pending' }
  | { status: 'success'; digest: string }
  | { status: 'error'; message: string };

/**
 * The reasons a per-match bet control may be disabled, mirroring the on-chain
 * abort codes (`betting.move`). `null` means the control is enabled.
 */
export type BetDisabledReason =
  | 'not-connected'
  | 'not-registered' // ENotRegistered=100
  | 'already-bet' // EAlreadyBet=101
  | 'window-closed' // EWindowClosed=104
  | 'round-locked' // ERoundLocked=105
  | null;

const SELECTION_LABEL: Record<Selection, string> = {
  [SELECTION_HOME]: 'Home',
  [SELECTION_DRAW]: 'Draw',
  [SELECTION_AWAY]: 'Away',
};

function isSelection(value: number): value is Selection {
  return value === SELECTION_HOME || value === SELECTION_DRAW || value === SELECTION_AWAY;
}

/**
 * Per-match bet form (AC-005/006). Renders 1X2 (Home/Draw/Away) for a group
 * match and winner-only (Home/Away) for a knockout match — the Draw option is
 * never offered on a knockout match (`EDrawOnKnockout`). The control is disabled
 * (not merely error-on-submit) for every shadowed abort condition; when the
 * viewer already has a bet, the existing pick is shown read-only.
 */
export function BetForm({
  competition,
  match,
  disabledReason,
  existingSelection,
  onBetPlaced,
}: {
  competition: CompetitionInfo;
  match: MatchInfo;
  disabledReason: BetDisabledReason;
  /** The viewer's existing pick on this match (0/1/2) or null if none. */
  existingSelection: number | null;
  onBetPlaced?: () => void;
}) {
  const account = useCurrentAccount();
  const dAppKit = useDAppKit();
  const knockout = isKnockoutMatch(competition, match);
  const options: Selection[] = knockout
    ? [SELECTION_HOME, SELECTION_AWAY]
    : [SELECTION_HOME, SELECTION_DRAW, SELECTION_AWAY];

  const [picked, setPicked] = useState<Selection | null>(null);
  const [tx, setTx] = useState<TxState>({ status: 'idle' });

  const home = slotLabel(competition, match.homeSlot);
  const away = slotLabel(competition, match.awaySlot);

  const locked = disabledReason !== null;
  const submitDisabled = locked || picked === null || tx.status === 'pending';

  async function handleBet() {
    if (picked === null || locked || account === null) return;
    setTx({ status: 'pending' });
    try {
      const transaction = buildPlaceBetTx({
        packageId: deployment.packageId,
        poolId: deployment.poolId,
        competitionId: deployment.competitionId,
        coinType: deployment.pool.coinType,
        matchIdx: match.idx,
        selection: picked,
      });
      const result = await dAppKit.signAndExecuteTransaction({ transaction });
      if (result.FailedTransaction) {
        const message = result.FailedTransaction.status.error?.message ?? 'Bet transaction failed';
        setTx({ status: 'error', message });
        return;
      }
      setTx({ status: 'success', digest: result.Transaction.digest });
      onBetPlaced?.();
    } catch (err) {
      const message = err instanceof Error ? err.message : 'Bet failed';
      setTx({ status: 'error', message });
    }
  }

  const reasonNotice: Record<NonNullable<BetDisabledReason>, string> = {
    'not-connected': 'Connect a wallet to bet.',
    'not-registered': 'Register in the pool to bet.',
    'already-bet': 'You already bet this match.',
    'window-closed': 'Betting window closed.',
    'round-locked': 'Round not open.',
  };

  // Show the existing pick read-only when one is known.
  const shownExisting =
    existingSelection !== null && isSelection(existingSelection)
      ? SELECTION_LABEL[existingSelection]
      : existingSelection !== null
        ? `#${existingSelection}`
        : null;

  return (
    <div className="bet-form">
      <div className="bet-teams">
        <strong>{home}</strong>
        <span className="muted"> vs </span>
        <strong>{away}</strong>
        <span className="muted"> · {knockout ? 'knockout' : 'group'}</span>
      </div>

      {shownExisting !== null ? (
        <p className="ok">Your pick: {shownExisting}</p>
      ) : (
        <fieldset disabled={locked} className="bet-options">
          {options.map((opt) => (
            <label key={opt}>
              <input
                type="radio"
                name={`bet-${match.idx}`}
                value={opt}
                checked={picked === opt}
                onChange={() => setPicked(opt)}
                disabled={locked}
              />
              {SELECTION_LABEL[opt]}
            </label>
          ))}
        </fieldset>
      )}

      {shownExisting === null && (
        <button type="button" onClick={handleBet} disabled={submitDisabled}>
          {tx.status === 'pending' ? 'Placing…' : 'Place bet'}
        </button>
      )}

      {locked && disabledReason !== null && shownExisting === null && (
        <p className="muted">{reasonNotice[disabledReason]}</p>
      )}
      {tx.status === 'success' && <p className="ok">Bet placed! Tx {tx.digest.slice(0, 10)}…</p>}
      {tx.status === 'error' && <p className="error">{tx.message}</p>}
    </div>
  );
}
