# C6 Integration Notes — AC-012 frontend scaffold

## Objective gate (GREEN)

```
cd frontend && pnpm install && pnpm build
install_exit=0
build_exit=0
```

Next.js production build compiles clean, strict TS type-check passes, 4 static
pages generated.

## dapp-kit / SDK path taken: REWRITE (doc-recommended)

Took the **SDK 2.0 rewrite path**, not the classic `@mysten/dapp-kit`. All three
rewrite packages resolved on the real npm registry and their shipped `.d.ts`
matched the briefing, so no fallback was needed.

- Client: `@mysten/sui/grpc` → `SuiGrpcClient` (constructor requires
  `{ network, baseUrl }`; testnet baseUrl `https://fullnode.testnet.sui.io:443`).
- DAppKit instance: `createDAppKit` from **`@mysten/dapp-kit-core`** (NOT
  `@mysten/dapp-kit-react` — the briefing said react, but the installed
  `2.0.3` re-exports the provider/hooks only; `createDAppKit` and the `Register`
  interface live in `@mysten/dapp-kit-core`). Verified against the shipped
  `dist/types-*.d.mts`.
- Provider + hooks: `@mysten/dapp-kit-react` → `DAppKitProvider`,
  `useCurrentAccount`, `useCurrentClient`.
- Wallet connect: `ConnectButton` from `@mysten/dapp-kit-react/ui` (Lit web
  component; no CSS import — removed in the rewrite).
- React Query NOT used (not required by the rewrite).
- Module augmentation targets `@mysten/dapp-kit-core` (`interface Register`),
  which is where `RegisteredDAppKit`/`ResolvedRegister` resolve from.

### Divergences from the briefing

1. `createDAppKit` import source is `@mysten/dapp-kit-core`, not
   `@mysten/dapp-kit-react` (briefing example showed react). Confirmed via the
   installed export maps.
2. `@types/node@^22.20.0` does not exist on npm (highest 22.x is `22.19.19`);
   pinned to `^22.19.19` so install resolves.

## Next.js app-router SSR handling

dapp-kit's wallet detection + Lit web components read `window`. The whole
interactive tree (`AppShell` = Providers + ConnectButton + PoolView) is loaded
from `src/app/page.tsx` via `next/dynamic` with `{ ssr: false }`. Because
`ssr:false` dynamic imports are disallowed in Server Components on Next 15,
`page.tsx` is itself `'use client'`.

## On-chain reads

`src/lib/sui.ts` reads the pool via
`client.core.getObject({ objectId: poolId, include: { json: true } })` and parses
the inline fields: `entry_fee`, `pot` (Balance value, inline), `state`,
`current_round`, `total_rounds`, `participant_count`, `registered` (vector),
`distribution`. Round status is derived client-side from `state` +
`current_round` (no stored per-round field). Viewer registration is checked by
membership in the `registered` vector read from content.

The pool is currently in **Configuring** state (state=0); the UI renders it
gracefully as "Configuring (not yet started)" with round status "Not started".

## Deferred to C7/C8 (TODOs)

- **Viewer score** (`scores: Table<address,u64>`) is table-backed and requires a
  `devInspect`/`simulateTransaction` read of `score_of<T>`; deferred. UI shows
  registration state from the `registered` vector and a placeholder for score.
- Registration could later use the on-chain `is_registered<T>` view via
  devInspect for table-accurate results; the vector-membership check is the
  scaffold approximation (equivalent for this pool since `registered` mirrors the
  `participants` table on register).
- Full betting / interaction flows (placing bets, paying entry fee) — C7/C8 own
  transaction-building.

## Installed versions

```
@mysten/sui@2.17.0
@mysten/dapp-kit-react@2.0.3
@mysten/dapp-kit-core@1.3.2
next@15.5.19
react@19.2.7
react-dom@19.2.7
typescript@5.9.3
```

## Files created

- frontend/package.json
- frontend/tsconfig.json
- frontend/next.config.mjs
- frontend/.gitignore
- frontend/src/app/layout.tsx
- frontend/src/app/page.tsx
- frontend/src/app/globals.css
- frontend/src/providers.tsx
- frontend/src/lib/dapp-kit.ts
- frontend/src/lib/sui.ts
- frontend/src/components/AppShell.tsx
- frontend/src/components/PoolView.tsx

(consumes existing frontend/src/config/deployment.json; not overwritten)
