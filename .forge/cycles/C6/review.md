# C6 Consolidated Review — AC-012

- **Cycle:** C6
- **Acceptance criterion:** AC-012
- **Deliverable:** Next.js + `@mysten/dapp-kit` (SDK 2.0 rewrite) frontend scaffold — wallet connect + read-only on-chain pool view (entry fee, pot, round status, participant count, viewer registration) read from the deployed testnet pool via `frontend/src/config/deployment.json`.
- **Reviewers (4, opus):** correctness, simplicity, security, sdk2-dappkit-idioms.
- **Objective gate:** `cd frontend && pnpm install && pnpm build` exits 0 — **VERIFIED GREEN**, plus `tsc --noEmit` clean.
- **Latest commit:** `67589a1` (remediation applied).

## Verdict

**PASS.** Zero critical and zero high findings across all four dimensions, both pre- and post-remediation. The pre-remediation raw reviewer totals were **critical: 0, high: 0, medium: 3, low: 8** across the four dimensions. After clustering by root cause these collapse to **2 medium clusters** (Cluster A, Cluster B) plus **standalone low nits**. Every cluster was remediated in commit `67589a1`, so the count of *open* clusters at every severity is now **0**. Two items are deferred per spec (not defects).

---

## Findings clustered by root cause

### Cluster A — Address normalization in registration membership check  ·  RESOLVED (67589a1)

- **Members:** COR-2 (correctness), SEC-2 (security)
- **Dimensions:** correctness, security
- **Severity:** medium
- **Issue:** `isRegistered` compared the wallet's `account.address` against entries of the on-chain `registered: vector<address>` with a raw `===` (and `.some()`), with no address normalization on either side. Sui addresses can differ in surface form (0x-prefix presence, hex case, leading-zero padding) between a wallet-supplied account address and gRPC/BCS-serialized vector entries, so a registered viewer could be silently shown as "not registered" once the pool has participants. Latent today (pool is Configuring, `registered` is empty), and it gates only a cosmetic UI label this cycle — but it is exactly the kind of address comparison that becomes a real bug if reused for an authorization gate in C7/C8.
- **Resolution:** `isRegistered` now reduces both sides to canonical form via the official `normalizeSuiAddress` from `@mysten/sui/utils` before the membership test, and uses `.includes()` on the normalized list:
  `pool.registered.map((addr) => normalizeSuiAddress(addr)).includes(normalizeSuiAddress(who))`. Padding/prefix/case differences can no longer produce a false "not registered".

### Cluster B — JSON-projection read fragility  ·  RESOLVED (67589a1)

- **Members:** COR-1 (correctness), IDM-1 (sdk2-dappkit-idioms)
- **Dimensions:** correctness, sdk2-dappkit-idioms
- **Severity:** medium
- **Issue:** The pool read used `client.core.getObject({ objectId, include: { json: true } })` and parsed `object.json` field-by-field with hard `BigInt(j.pot)` / direct key access. The installed `@mysten/sui` client types explicitly warn that the `json` shape "may vary between different API implementations (JSON-RPC vs gRPC or GraphQL)" and recommend the BCS `content` path for transport-stable data. The flattening of `Balance<T>` `pot` to a bare string is doc-confirmed only for the JSON-RPC `content.fields` path, not for the gRPC `json` projection. If gRPC instead emitted `pot: { value: "..." }` (object) or a number, `BigInt(j.pot)` would throw or lose u64 precision and the whole view would drop into the error state. Latent (pot is currently 0 in Configuring), but the single highest-risk parse and had no fallback. Same class of fragility applied to all inline u64 fields.
- **Resolution:** Read still uses `include: { json: true }`, but every field access is now guarded by defensive coercion helpers (`asBigInt` / `asNumber` / `asAddress` / `asAddressArray` / `asNumberArray`) that accept both the flattened (gRPC) and the nested `{ value: ... }` (JSON-RPC) shapes and never throw. `fetchPoolState` / `parsePoolJson` now return a non-throwing `PoolStateResult` discriminated union (`{ available: true, pool }` | `{ available: false, reason }`), so a null/odd-shaped `json` blob or a read error surfaces as an "unavailable" state for the UI to render rather than crashing.

### Standalone low nits  ·  RESOLVED (67589a1)

Each addressed individually; none warranted clustering.

- **SIM-1 (simplicity, low) — over-export.** `TESTNET_FULLNODE_URL` was exported from `lib/dapp-kit.ts` but only consumed in-module. **Resolved:** the fullnode URL is now a module-private `FULLNODE_URLS` map (no widened public surface).
- **SIM-3 (simplicity, low) — unused parsed field.** `distributionBps` was parsed but read by no component. **Resolved:** it is now rendered in the view as the prize/distribution split, so the parse has a consumer.
- **SIM-4 (simplicity, low) — `.some(eq)` vs `.includes`.** The membership check used `.some((addr) => addr === who)`. **Resolved:** rewritten as `.includes()` on the normalized list (also part of Cluster A's fix).
- **SEC-1 (security, low) / IDM-2 (sdk2-dappkit-idioms, low) — endpoint/network single source of truth.** The transport `baseUrl` was a hardcoded testnet const decoupled from `deployment.network`, and `networks: [deployment.network] as const` widened to `string[]` rather than a literal tuple. **Resolved:** the `baseUrl` is now derived from the network via the `FULLNODE_URLS` map keyed by `deployment.network`, making the declared network and its endpoint a single source of truth; the network literal is sourced once from `deployment.network` and reused for `networks` / `defaultNetwork`.

### Noted, not a defect (correct-by-omission)

- **COR-3 (correctness, low) — viewer score omitted.** The viewer score (`scores: Table<address,u64>`) is intentionally deferred (requires a `devInspect` read of `score_of<T>`); the UI shows registration status with no wrong `0` placeholder. This is correct-by-omission, not a defect. See Deferred below.

---

## Deferred per spec (NOT defects)

1. **Viewer score via `devInspect` of `score_of<T>`** — table-backed (`scores: Table<address,u64>`) read requires a `devInspect`/`simulateTransaction` call; deferred to C7/C8.
2. **Transaction-building** — entry-fee payment and bet placement (all signing flows); deferred to C7/C8. This cycle is read-only by design.

---

## What was verified

- **Build + types green.** `cd frontend && pnpm install && pnpm build` exits 0; `tsc --noEmit` clean (strict TS); 4 static pages generated.
- **On-chain read path matches the Move struct.** Field names (`entry_fee`, `pot`, `state`, `current_round`, `total_rounds`, `participant_count`, `registered`, `distribution`) match `sources/pool.move` exactly; MIST→SUI conversion is integer-based (no float precision loss); round-status derivation mirrors the on-chain lifecycle logic.
- **No removed SDK-1.x APIs.** No `@mysten/sui/client` `SuiClient`, `getFullnodeUrl`, `SuiClientProvider`/`WalletProvider`/`createNetworkConfig`, `useSuiClientQuery`/`useConnectWallet`, classic `@mysten/dapp-kit`, or its `dist/index.css` import. Uses the SDK 2.0 `client.core.getObject({ objectId, include })` shape, `createDAppKit` + `SuiGrpcClient`, and `@mysten/dapp-kit-react` hooks. Every API call was checked against installed `node_modules` types.
- **No secrets.** `deployment.json` holds only public object IDs, tx digests, and a public deployer address — no keys/mnemonics. All deps are official `@mysten/*` / `next` / `react`, no postinstall scripts.
- **Read-only / no signing.** Only `useCurrentAccount` + `useCurrentClient` reads; no signing, auto-sign, or autoConnect. No XSS sinks (no `dangerouslySetInnerHTML`/`innerHTML`); the only chain-derived value (`account.address`) is React-escaped and used solely in a normalized `===`/`includes` comparison.

---

## Machine-readable cluster summary

```cluster-summary
critical: 0
high: 0
medium: 0
low: 0
resolved: 6
deferred: 2
status: pass
```
