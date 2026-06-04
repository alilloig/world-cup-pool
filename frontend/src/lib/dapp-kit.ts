import { createDAppKit } from '@mysten/dapp-kit-core';
import { SuiGrpcClient } from '@mysten/sui/grpc';

import deployment from '@/config/deployment.json';

/**
 * gRPC fullnode base URLs per network. Sui SDK 2.0 clients require an explicit
 * `network` plus a transport `baseUrl`; keying this map by network keeps the
 * network selection (from deployment.json) and its base URL as a single source
 * of truth (SEC-1 / IDM-2). Module-private — only the client factory below
 * consumes it (SIM).
 */
const FULLNODE_URLS: Record<string, string> = {
  testnet: 'https://fullnode.testnet.sui.io:443',
  mainnet: 'https://fullnode.mainnet.sui.io:443',
  devnet: 'https://fullnode.devnet.sui.io:443',
};

/** Single configured network, sourced from deployment.json. */
const NETWORK = deployment.network;

/**
 * The single DAppKit instance for the app. Created once at module load and
 * shared through the React provider. Wallet detection runs in the browser, so
 * the provider that consumes this must be loaded client-side only (ssr: false).
 */
export const dAppKit = createDAppKit({
  networks: [NETWORK] as const,
  defaultNetwork: NETWORK,
  createClient: (network) =>
    new SuiGrpcClient({
      network,
      baseUrl: FULLNODE_URLS[network] ?? FULLNODE_URLS.testnet,
    }),
});

declare module '@mysten/dapp-kit-core' {
  interface Register {
    dAppKit: typeof dAppKit;
  }
}
