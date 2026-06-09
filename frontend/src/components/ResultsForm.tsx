'use client';

import { useDAppKit, useCurrentClient } from '@mysten/dapp-kit-react';
import { useEffect, useMemo, useState } from 'react';

import {
  type CompetitionData,
  roundIsKnockout,
  roundName,
} from '@/lib/competition';
import deployment from '@/config/deployment.json';
import { POOL_STATE, type PoolState } from '@/lib/sui';
import {
  buildSubmitGroupResultsTx,
  buildSubmitKnockoutResultsTx,
  fetchResolvedSlots,
  NO_TEAM_SENTINEL,
  type ResolvedSlot,
} from '@/lib/tx';

interface ResultsFormProps {
  pool: PoolState;
  competition: CompetitionData;
  /** Called after results are submitted so the parent can refresh state. */
  onSubmitted: () => void;
}

/** Outcome sentinels (sources/pool.move): a match winner is HOME / DRAW / AWAY. */
const WINNER_HOME = 0;
const WINNER_DRAW = 1;
const WINNER_AWAY = 2;

type SubmitState =
  | { status: 'idle' }
  | { status: 'submitting' }
  | { status: 'error'; message: string }
  | { status: 'success'; digest: string };

/**
 * Why the results form is disabled — mirrors the on-chain aborts the admin
 * flow would hit (`ENotConcluded`/`ERoundResolved`) without letting them fire.
 */
type ResultsDisabledReason = 'pool-inactive' | 'all-resolved' | null;

const DISABLED_HINTS: Record<NonNullable<ResultsDisabledReason>, string> = {
  'pool-inactive': 'Results can only be submitted while the pool is active.',
  'all-resolved': 'Every round has been resolved — conclude the pool to pay out.',
};

/**
 * Admin form to submit results for the CURRENT round (AC — admin flow).
 * PoolCap-gated on chain (`EWrongCap`); this form is only rendered by
 * `AdminPanel` for the cap-owning account. The whole form is DISABLED (not
 * merely erroring on submit) when the pool is not Active or every round is
 * already resolved.
 *
 * For a knockout round each match offers HOME/AWAY only (a DRAW aborts
 * `EBadResults`); for the group round (round 0) it offers HOME/DRAW/AWAY and
 * additionally collects the seeding vector feeding the next (first knockout)
 * round — `[m0.home, m0.away, m1.home, m1.away, ...]`, each slot a team index or
 * the no-team sentinel.
 */
export function ResultsForm({ pool, competition, onSubmitted }: ResultsFormProps) {
  const dAppKit = useDAppKit();
  const client = useCurrentClient();
  const roundIdx = pool.currentRound;
  const knockout = roundIsKnockout(competition, roundIdx);

  // Matches of the current round, in competition order (same as MatchList).
  const matches = useMemo(
    () => competition.matches.filter((m) => m.round === roundIdx),
    [competition, roundIdx],
  );

  // For a knockout round the real teams come from the pool's seeded slots
  // (the frozen competition still carries the no-team sentinel) — resolve them
  // so the admin sees who actually plays instead of "TBD vs TBD".
  const [resolvedSlots, setResolvedSlots] = useState<Map<number, ResolvedSlot>>(
    new Map(),
  );
  useEffect(() => {
    if (!knockout) {
      setResolvedSlots(new Map());
      return;
    }
    let cancelled = false;
    fetchResolvedSlots(
      client,
      matches.map((m) => m.index),
    )
      .then((map) => {
        if (!cancelled) setResolvedSlots(map);
      })
      .catch(() => {
        if (!cancelled) setResolvedSlots(new Map());
      });
    return () => {
      cancelled = true;
    };
  }, [client, knockout, matches]);

  // Next-round match count — drives the group seeding vector length (2 slots
  // per next-round match). 0 when there is no next round (e.g. the Final).
  const nextRoundMatchCount = useMemo(
    () => competition.matches.filter((m) => m.round === roundIdx + 1).length,
    [competition, roundIdx],
  );

  // Per-match winner picks (null until chosen) and per-slot seeding strings.
  const [winners, setWinners] = useState<(number | null)[]>(() =>
    matches.map(() => null),
  );
  // Seeding is only meaningful for non-knockout rounds; one text input per slot,
  // empty = the no-team sentinel.
  const [seeding, setSeeding] = useState<string[]>(() =>
    !knockout ? Array.from({ length: nextRoundMatchCount * 2 }, () => '') : [],
  );
  const [submit, setSubmit] = useState<SubmitState>({ status: 'idle' });

  const poolActive = pool.state === POOL_STATE.ACTIVE;
  const allResolved = pool.currentRound >= pool.totalRounds;
  const submitting = submit.status === 'submitting';

  let disabledReason: ResultsDisabledReason = null;
  if (!poolActive) disabledReason = 'pool-inactive';
  else if (allResolved) disabledReason = 'all-resolved';

  const allWinnersChosen =
    matches.length > 0 && winners.every((w) => w !== null);
  const canSubmit =
    disabledReason === null && !submitting && allWinnersChosen;

  function setWinner(i: number, value: number) {
    setWinners((prev) => {
      const next = [...prev];
      next[i] = value;
      return next;
    });
  }

  function setSeedSlot(i: number, value: string) {
    setSeeding((prev) => {
      const next = [...prev];
      next[i] = value;
      return next;
    });
  }

  async function handleSubmit() {
    if (!canSubmit) return;
    // Winners are all chosen (guarded by `canSubmit`); narrow to numbers.
    const winnerBytes = winners.map((w) => w ?? WINNER_HOME);
    setSubmit({ status: 'submitting' });
    try {
      const tx = !knockout
        ? buildSubmitGroupResultsTx({
            packageId: deployment.packageId,
            poolId: deployment.poolId,
            capId: deployment.poolCap,
            competitionId: deployment.competitionId,
            coinType: deployment.pool.coinType,
            roundIdx,
            winners: winnerBytes,
            // An empty slot becomes the no-team sentinel; a number is parsed
            // as a team index (the chain re-asserts `entry < team_count`).
            seeding: seeding.map((s) => {
              const trimmed = s.trim();
              if (trimmed === '') return NO_TEAM_SENTINEL;
              return BigInt(trimmed);
            }),
          })
        : buildSubmitKnockoutResultsTx({
            packageId: deployment.packageId,
            poolId: deployment.poolId,
            capId: deployment.poolCap,
            competitionId: deployment.competitionId,
            coinType: deployment.pool.coinType,
            roundIdx,
            winners: winnerBytes,
          });
      const result = await dAppKit.signAndExecuteTransaction({ transaction: tx });
      if (result.FailedTransaction) {
        const message =
          result.FailedTransaction.status.error?.message ??
          'Results transaction failed';
        setSubmit({ status: 'error', message });
        return;
      }
      setSubmit({ status: 'success', digest: result.Transaction.digest });
      onSubmitted();
    } catch (err: unknown) {
      const message =
        err instanceof Error ? err.message : 'Could not submit results';
      setSubmit({ status: 'error', message });
    }
  }

  return (
    <div className="results-form">
      <h3>
        Submit results · {roundName(competition, roundIdx)}{' '}
        <span className="muted">· round {roundIdx}</span>
        {knockout ? <span className="muted"> · knockout</span> : null}
      </h3>

      {disabledReason !== null ? (
        <p className="muted">{DISABLED_HINTS[disabledReason]}</p>
      ) : null}

      {matches.length === 0 ? (
        <p className="muted">This round has no scheduled matches.</p>
      ) : (
        <ul className="match-list">
          {matches.map((m, i) => {
            const resolved = resolvedSlots.get(m.index);
            const homeName =
              resolved !== undefined
                ? competition.teamNames[resolved.home] ?? m.homeName
                : m.homeName;
            const awayName =
              resolved !== undefined
                ? competition.teamNames[resolved.away] ?? m.awayName
                : m.awayName;
            return (
            <li key={m.index} className="match">
              <div className="match-teams">
                {homeName || 'TBD'} vs {awayName || 'TBD'}
                <span className="muted"> · match #{m.index}</span>
              </div>
              <div
                className="bet-options"
                role="radiogroup"
                aria-label={`Winner of match ${m.index}`}
              >
                <label className="bet-option">
                  <input
                    type="radio"
                    name={`winner-${m.index}`}
                    checked={winners[i] === WINNER_HOME}
                    disabled={disabledReason !== null || submitting}
                    onChange={() => setWinner(i, WINNER_HOME)}
                  />
                  Home
                </label>
                {!knockout ? (
                  <label className="bet-option">
                    <input
                      type="radio"
                      name={`winner-${m.index}`}
                      checked={winners[i] === WINNER_DRAW}
                      disabled={disabledReason !== null || submitting}
                      onChange={() => setWinner(i, WINNER_DRAW)}
                    />
                    Draw
                  </label>
                ) : null}
                <label className="bet-option">
                  <input
                    type="radio"
                    name={`winner-${m.index}`}
                    checked={winners[i] === WINNER_AWAY}
                    disabled={disabledReason !== null || submitting}
                    onChange={() => setWinner(i, WINNER_AWAY)}
                  />
                  Away
                </label>
              </div>
            </li>
            );
          })}
        </ul>
      )}

      {!knockout ? (
        <div className="seeding">
          <h4>Next-round seeding</h4>
          <p className="muted">
            Team index feeding each {roundName(competition, roundIdx + 1)} slot —
            two per match (home, away). Leave a slot empty for the no-team
            sentinel.
          </p>
          {nextRoundMatchCount === 0 ? (
            <p className="muted">The next round has no scheduled matches.</p>
          ) : (
            <ul className="match-list">
              {Array.from({ length: nextRoundMatchCount }, (_, matchI) => (
                <li key={matchI} className="match">
                  <div className="match-teams">
                    {roundName(competition, roundIdx + 1)} match #{matchI}
                  </div>
                  <div className="seeding-slots">
                    <label>
                      Home
                      <input
                        type="number"
                        min={0}
                        inputMode="numeric"
                        value={seeding[matchI * 2] ?? ''}
                        disabled={disabledReason !== null || submitting}
                        onChange={(e) => setSeedSlot(matchI * 2, e.target.value)}
                      />
                    </label>
                    <label>
                      Away
                      <input
                        type="number"
                        min={0}
                        inputMode="numeric"
                        value={seeding[matchI * 2 + 1] ?? ''}
                        disabled={disabledReason !== null || submitting}
                        onChange={(e) =>
                          setSeedSlot(matchI * 2 + 1, e.target.value)
                        }
                      />
                    </label>
                  </div>
                </li>
              ))}
            </ul>
          )}
        </div>
      ) : null}

      <button type="button" onClick={handleSubmit} disabled={!canSubmit}>
        {submitting ? 'Submitting…' : 'Submit results'}
      </button>
      {disabledReason === null && !allWinnersChosen && matches.length > 0 ? (
        <p className="muted">Pick a winner for every match to submit.</p>
      ) : null}
      {submit.status === 'error' ? (
        <p className="error">Could not submit results: {submit.message}</p>
      ) : null}
      {submit.status === 'success' ? (
        <p className="ok">Results submitted — tx {submit.digest.slice(0, 10)}…</p>
      ) : null}
    </div>
  );
}
