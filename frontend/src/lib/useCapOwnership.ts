'use client';

import { useCurrentAccount, useCurrentClient } from '@mysten/dapp-kit-react';
import { normalizeSuiAddress } from '@mysten/sui/utils';
import { useEffect, useState } from 'react';

/**
 * Tri-state ownership of a capability object:
 *  - `undefined` = not yet read / no account connected;
 *  - `null` = the owner read failed (treat as unknown — the on-chain `EWrongCap`
 *    assert remains the real backstop);
 *  - `boolean` = a definitive owner match / mismatch.
 */
export type CapOwnership = boolean | null | undefined;

/**
 * Read a capability object's owner via the gRPC core API and compare its
 * `AddressOwner` (normalized) to the connected account. Shared by the
 * PoolCap-gated `AdminPanel` and the BookieCap-gated `BookieAdminPanel` so the
 * gate lives in one place rather than being copy-pasted per panel.
 */
export function useCapOwnership(capObjectId: string): CapOwnership {
  const client = useCurrentClient();
  const account = useCurrentAccount();
  const [isOwner, setIsOwner] = useState<CapOwnership>(undefined);

  useEffect(() => {
    if (!account) {
      setIsOwner(undefined);
      return;
    }
    let cancelled = false;
    setIsOwner(undefined);
    client.core
      .getObject({ objectId: capObjectId })
      .then(({ object }) => {
        if (cancelled) return;
        const owner = object.owner;
        if (owner && owner.$kind === 'AddressOwner') {
          setIsOwner(
            normalizeSuiAddress(owner.AddressOwner) ===
              normalizeSuiAddress(account.address),
          );
        } else {
          // Not address-owned (shared/immutable/etc.) — unexpected; let the
          // chain decide via `EWrongCap`.
          setIsOwner(null);
        }
      })
      .catch(() => {
        if (!cancelled) setIsOwner(null);
      });
    return () => {
      cancelled = true;
    };
  }, [client, account, capObjectId]);

  return isOwner;
}
