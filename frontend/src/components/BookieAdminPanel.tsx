'use client';

import {
  useCurrentAccount,
  useCurrentClient,
  useDAppKit,
} from '@mysten/dapp-kit-react';
import { normalizeSuiAddress } from '@mysten/sui/utils';
import { useEffect, useState } from 'react';

import deployment from '@/config/deployment.json';
import {
  buildCreateCompetitionTx,
  buildCreatePoolTx,
  createdObjectsFromResult,
  type CreatedObject,
  type NewBracketInput,
  type NewMatchInput,
  type NewRoundInput,
} from '@/lib/tx';

/** BookieCap-ownership gate state (same tri-state as the PoolCap gate). */
type CapOwnership = boolean | null | undefined;

type TxState =
  | { status: 'idle' }
  | { status: 'submitting'; what: 'competition' | 'pool' }
  | { status: 'error'; message: string }
  | {
      status: 'success';
      what: 'competition' | 'pool';
      digest: string;
      created: CreatedObject[];
    };

/** A match row in the form (slots as strings; '' = no-team sentinel). */
interface MatchRow {
  round: string;
  homeSlot: string;
  awaySlot: string;
  /** `datetime-local` value; converted to epoch ms at submit. */
  kickoff: string;
  weight: string;
}

let rowKey = 0;
const nextKey = () => `r${rowKey++}`;

/**
 * Tournament admin — visible ONLY to the holder of the singleton BookieCap
 * (`deployment.bookieCap`), read from chain and compared to the connected
 * account (a non-owner sees nothing). Exposes the BookieCap-gated privileged
 * function `competition::create_competition` via a structured builder, plus the
 * "spin up a pool for a competition" step (`pool::create_pool`, which mints a
 * PoolCap to the operator). Both surface the new on-chain object ids so the
 * operator can wire them into `deployment.json`.
 */
export function BookieAdminPanel() {
  const client = useCurrentClient();
  const account = useCurrentAccount();
  const dAppKit = useDAppKit();
  const [isOwner, setIsOwner] = useState<CapOwnership>(undefined);
  const [tx, setTx] = useState<TxState>({ status: 'idle' });

  // --- Create-competition form state (prefilled with a minimal example) ---
  const [teams, setTeams] = useState('Alpha FC\nBeta FC\nGamma FC\nDelta FC');
  const [rounds, setRounds] = useState<(NewRoundInput & { key: string })[]>([
    { key: nextKey(), name: 'Group Stage', knockout: false },
    { key: nextKey(), name: 'Semi-finals', knockout: true },
    { key: nextKey(), name: 'Final', knockout: true },
  ]);
  const [matches, setMatches] = useState<(MatchRow & { key: string })[]>([
    { key: nextKey(), round: '0', homeSlot: '0', awaySlot: '1', kickoff: '', weight: '1' },
    { key: nextKey(), round: '0', homeSlot: '2', awaySlot: '3', kickoff: '', weight: '1' },
  ]);
  const [brackets, setBrackets] = useState<(NewBracketInput & { key: string })[]>([]);

  // --- Create-pool form state ---
  const [poolCompetitionId, setPoolCompetitionId] = useState(deployment.competitionId);
  const [poolCoinType, setPoolCoinType] = useState(deployment.pool.coinType);

  // Read the BookieCap's owner and compare it to the connected account.
  useEffect(() => {
    if (!account) {
      setIsOwner(undefined);
      return;
    }
    let cancelled = false;
    setIsOwner(undefined);
    client.core
      .getObject({ objectId: deployment.bookieCap })
      .then(({ object }) => {
        if (cancelled) return;
        const owner = object.owner;
        if (owner && owner.$kind === 'AddressOwner') {
          setIsOwner(
            normalizeSuiAddress(owner.AddressOwner) ===
              normalizeSuiAddress(account.address),
          );
        } else {
          setIsOwner(null);
        }
      })
      .catch(() => {
        if (!cancelled) setIsOwner(null);
      });
    return () => {
      cancelled = true;
    };
  }, [client, account]);

  // A non-owner (definitive `false`) sees no tournament controls at all.
  if (!account || isOwner === false) return null;

  const submitting = tx.status === 'submitting';
  const teamNames = teams
    .split('\n')
    .map((t) => t.trim())
    .filter((t) => t !== '');

  async function execute(
    what: 'competition' | 'pool',
    transaction: ReturnType<typeof buildCreatePoolTx>,
  ) {
    setTx({ status: 'submitting', what });
    try {
      const result = await dAppKit.signAndExecuteTransaction({ transaction });
      if (result.FailedTransaction) {
        setTx({
          status: 'error',
          message:
            result.FailedTransaction.status.error?.message ?? 'Transaction failed',
        });
        return;
      }
      setTx({
        status: 'success',
        what,
        digest: result.Transaction.digest,
        created: createdObjectsFromResult(result),
      });
    } catch (err: unknown) {
      setTx({
        status: 'error',
        message: err instanceof Error ? err.message : 'Transaction failed',
      });
    }
  }

  function handleCreateCompetition() {
    const parsedMatches: NewMatchInput[] = matches.map((m) => ({
      round: Number(m.round) || 0,
      homeSlot: m.homeSlot.trim() === '' ? null : Number(m.homeSlot),
      awaySlot: m.awaySlot.trim() === '' ? null : Number(m.awaySlot),
      kickoffMs: BigInt(m.kickoff ? new Date(m.kickoff).getTime() : 0),
      weight: Number(m.weight) || 0,
    }));
    execute(
      'competition',
      buildCreateCompetitionTx({
        packageId: deployment.packageId,
        bookieCapId: deployment.bookieCap,
        teamNames,
        rounds: rounds.map(({ name, knockout }) => ({ name, knockout })),
        matches: parsedMatches,
        brackets: brackets.map(({ fromMatch, toMatch, toSlot }) => ({
          fromMatch,
          toMatch,
          toSlot,
        })),
      }),
    );
  }

  function handleCreatePool() {
    if (!account) return;
    execute(
      'pool',
      buildCreatePoolTx({
        packageId: deployment.packageId,
        competitionId: poolCompetitionId.trim(),
        coinType: poolCoinType.trim(),
        recipient: account.address,
      }),
    );
  }

  const competitionValid =
    teamNames.length >= 2 && rounds.length >= 1 && matches.length >= 1;

  return (
    <section className="card">
      <h2>Tournament admin</h2>
      <p className="eyebrow">BookieCap holder</p>
      {isOwner === null ? (
        <p className="muted">
          Could not confirm BookieCap ownership — actions will fail unless this
          wallet holds the cap (on-chain <code>EWrongCap</code>).
        </p>
      ) : null}

      {/* ---------- Create competition ---------- */}
      <div className="bookie-create">
        <h3>Create competition</h3>
        <p className="muted">
          Author a new frozen competition template. Teams are referenced by index
          (0-based) in match slots; leave a slot empty for an unseeded knockout
          slot.
        </p>

        <label className="field">
          <span className="lbl">Teams (one per line)</span>
          <textarea
            rows={4}
            value={teams}
            disabled={submitting}
            onChange={(e) => setTeams(e.target.value)}
          />
          <span className="muted">{teamNames.length} teams</span>
        </label>

        {/* Rounds */}
        <div className="field">
          <span className="lbl">Rounds</span>
          {rounds.map((r, i) => (
            <div key={r.key} className="builder-row">
              <input
                type="text"
                placeholder="Round name"
                value={r.name}
                disabled={submitting}
                onChange={(e) =>
                  setRounds((prev) =>
                    prev.map((x, j) => (j === i ? { ...x, name: e.target.value } : x)),
                  )
                }
              />
              <label className="inline-check">
                <input
                  type="checkbox"
                  checked={r.knockout}
                  disabled={submitting}
                  onChange={(e) =>
                    setRounds((prev) =>
                      prev.map((x, j) =>
                        j === i ? { ...x, knockout: e.target.checked } : x,
                      ),
                    )
                  }
                />
                knockout
              </label>
              <span className="muted">round {i}</span>
              <button
                type="button"
                className="row-remove"
                disabled={submitting}
                onClick={() => setRounds((prev) => prev.filter((_, j) => j !== i))}
              >
                ✕
              </button>
            </div>
          ))}
          <button
            type="button"
            className="row-add"
            disabled={submitting}
            onClick={() =>
              setRounds((prev) => [
                ...prev,
                { key: nextKey(), name: '', knockout: true },
              ])
            }
          >
            + Add round
          </button>
        </div>

        {/* Matches */}
        <div className="field">
          <span className="lbl">Matches</span>
          {matches.map((m, i) => (
            <div key={m.key} className="builder-row">
              <input
                type="number"
                min={0}
                placeholder="round"
                title="round index"
                value={m.round}
                disabled={submitting}
                onChange={(e) => updateMatch(setMatches, i, { round: e.target.value })}
              />
              <input
                type="number"
                min={0}
                placeholder="home"
                title="home team index (blank = TBD)"
                value={m.homeSlot}
                disabled={submitting}
                onChange={(e) => updateMatch(setMatches, i, { homeSlot: e.target.value })}
              />
              <input
                type="number"
                min={0}
                placeholder="away"
                title="away team index (blank = TBD)"
                value={m.awaySlot}
                disabled={submitting}
                onChange={(e) => updateMatch(setMatches, i, { awaySlot: e.target.value })}
              />
              <input
                type="datetime-local"
                title="kickoff"
                value={m.kickoff}
                disabled={submitting}
                onChange={(e) => updateMatch(setMatches, i, { kickoff: e.target.value })}
              />
              <input
                type="number"
                min={0}
                placeholder="pts"
                title="points weight"
                value={m.weight}
                disabled={submitting}
                onChange={(e) => updateMatch(setMatches, i, { weight: e.target.value })}
              />
              <span className="muted">#{i}</span>
              <button
                type="button"
                className="row-remove"
                disabled={submitting}
                onClick={() => setMatches((prev) => prev.filter((_, j) => j !== i))}
              >
                ✕
              </button>
            </div>
          ))}
          <button
            type="button"
            className="row-add"
            disabled={submitting}
            onClick={() =>
              setMatches((prev) => [
                ...prev,
                { key: nextKey(), round: '1', homeSlot: '', awaySlot: '', kickoff: '', weight: '5' },
              ])
            }
          >
            + Add match
          </button>
        </div>

        {/* Bracket refs */}
        <div className="field">
          <span className="lbl">Bracket refs (winner of a match seeds a later slot)</span>
          {brackets.map((b, i) => (
            <div key={b.key} className="builder-row">
              <input
                type="number"
                min={0}
                placeholder="from match #"
                title="from match index"
                value={b.fromMatch}
                disabled={submitting}
                onChange={(e) =>
                  setBrackets((prev) =>
                    prev.map((x, j) =>
                      j === i ? { ...x, fromMatch: Number(e.target.value) || 0 } : x,
                    ),
                  )
                }
              />
              <input
                type="number"
                min={0}
                placeholder="to match #"
                title="to match index"
                value={b.toMatch}
                disabled={submitting}
                onChange={(e) =>
                  setBrackets((prev) =>
                    prev.map((x, j) =>
                      j === i ? { ...x, toMatch: Number(e.target.value) || 0 } : x,
                    ),
                  )
                }
              />
              <input
                type="number"
                min={0}
                max={1}
                placeholder="to slot (0/1)"
                title="to slot (0=home, 1=away)"
                value={b.toSlot}
                disabled={submitting}
                onChange={(e) =>
                  setBrackets((prev) =>
                    prev.map((x, j) =>
                      j === i ? { ...x, toSlot: Number(e.target.value) || 0 } : x,
                    ),
                  )
                }
              />
              <button
                type="button"
                className="row-remove"
                disabled={submitting}
                onClick={() => setBrackets((prev) => prev.filter((_, j) => j !== i))}
              >
                ✕
              </button>
            </div>
          ))}
          <button
            type="button"
            className="row-add"
            disabled={submitting}
            onClick={() =>
              setBrackets((prev) => [
                ...prev,
                { key: nextKey(), fromMatch: 0, toMatch: 0, toSlot: 0 },
              ])
            }
          >
            + Add bracket ref
          </button>
        </div>

        <button
          type="button"
          disabled={!competitionValid || submitting}
          onClick={handleCreateCompetition}
        >
          {submitting && tx.status === 'submitting' && tx.what === 'competition'
            ? 'Creating…'
            : 'Create competition'}
        </button>
        {!competitionValid ? (
          <p className="muted">Need at least 2 teams, 1 round, and 1 match.</p>
        ) : null}
      </div>

      {/* ---------- Create pool ---------- */}
      <div className="bookie-create">
        <h3>Create pool</h3>
        <p className="muted">
          Spin up a new pool for a competition. The PoolCap is sent to your
          wallet; configure and activate it from the Pool admin section.
        </p>
        <label className="field">
          <span className="lbl">Competition ID</span>
          <input
            type="text"
            value={poolCompetitionId}
            disabled={submitting}
            onChange={(e) => setPoolCompetitionId(e.target.value)}
          />
        </label>
        <label className="field">
          <span className="lbl">Coin type</span>
          <input
            type="text"
            value={poolCoinType}
            disabled={submitting}
            onChange={(e) => setPoolCoinType(e.target.value)}
          />
        </label>
        <button
          type="button"
          disabled={submitting || poolCompetitionId.trim() === '' || poolCoinType.trim() === ''}
          onClick={handleCreatePool}
        >
          {submitting && tx.status === 'submitting' && tx.what === 'pool'
            ? 'Creating…'
            : 'Create pool'}
        </button>
      </div>

      {/* ---------- Result feedback ---------- */}
      {tx.status === 'error' ? (
        <p className="error">Could not complete: {tx.message}</p>
      ) : null}
      {tx.status === 'success' ? (
        <div className="ok">
          <p>
            {tx.what === 'competition' ? 'Competition created' : 'Pool created'} — tx{' '}
            {tx.digest.slice(0, 10)}…
          </p>
          {tx.created.length > 0 ? (
            <ul className="created-list">
              {tx.created.map((c) => (
                <li key={c.objectId} className="mono">
                  {labelForCreated(c)}: {c.objectId}
                </li>
              ))}
            </ul>
          ) : null}
          <p className="muted">Wire the new id(s) into deployment.json to point the app at them.</p>
        </div>
      ) : null}
    </section>
  );
}

/** Human label for a created object based on its owner kind. */
function labelForCreated(c: CreatedObject): string {
  if (c.ownerKind === 'Immutable') return 'Competition (frozen)';
  if (c.ownerKind === 'Shared') return 'Pool (shared)';
  if (c.ownerKind === 'AddressOwner') return 'PoolCap';
  return 'Object';
}

/** Patch one match row immutably. */
function updateMatch(
  setMatches: React.Dispatch<React.SetStateAction<(MatchRow & { key: string })[]>>,
  index: number,
  patch: Partial<MatchRow>,
) {
  setMatches((prev) => prev.map((m, j) => (j === index ? { ...m, ...patch } : m)));
}
