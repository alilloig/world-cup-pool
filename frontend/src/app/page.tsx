'use client';

import dynamic from 'next/dynamic';

// dapp-kit's wallet detection + Lit web components touch `window`, so the whole
// interactive shell must be client-only. Disable SSR for it.
const AppShell = dynamic(
  () => import('@/components/AppShell').then((m) => m.AppShell),
  {
    ssr: false,
    loading: () => <p style={{ padding: '2rem' }}>Loading…</p>,
  },
);

export default function Page() {
  return <AppShell />;
}
