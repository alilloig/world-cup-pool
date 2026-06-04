'use client';

import { DAppKitProvider } from '@mysten/dapp-kit-react';
import type { ReactNode } from 'react';

import { dAppKit } from '@/lib/dapp-kit';

/**
 * App-wide provider stack. Holds the DAppKit context (Sui testnet client +
 * wallet provider). This module is 'use client'; because wallet detection
 * touches `window`, the page loads it via `next/dynamic` with `ssr: false`.
 */
export function Providers({ children }: { children: ReactNode }) {
  return <DAppKitProvider dAppKit={dAppKit}>{children}</DAppKitProvider>;
}
