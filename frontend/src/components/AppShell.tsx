'use client';

import { ConnectButton } from '@mysten/dapp-kit-react/ui';

import { PoolView } from '@/components/PoolView';
import { Providers } from '@/providers';

/**
 * Client-only app shell: provider stack + wallet connect + pool view. The
 * underlying dapp-kit UI is a set of Lit web components that read `window`, so
 * the page mounts this whole tree via `next/dynamic` with `ssr: false`.
 */
export function AppShell() {
  return (
    <Providers>
      <header className="topbar">
        <h1>Sui World Cup Pool</h1>
        <ConnectButton />
      </header>
      <main className="content">
        <PoolView />
      </main>
    </Providers>
  );
}
