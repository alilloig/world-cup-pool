import { createDAppKit } from '@mysten/dapp-kit-core';
import { SuiGrpcClient } from '@mysten/sui/grpc';

import deployment from '@/config/deployment.json';

/**
 * Testnet gRPC fullnode base URL. Sui SDK 2.0 clients require an explicit
 * `network` plus a transport `baseUrl`.
 */
export const TESTNET_FULLNODE_URL = 'https://fullnode.testnet.sui.io:443';

/**
 * The single DAppKit instance for the app. Created once at module load and
 * shared through the React provider. Wallet detection runs in the browser, so
 * the provider that consumes this must be loaded client-side only (ssr: false).
 */
export const dAppKit = createDAppKit({
  networks: [deployment.network] as const,
  defaultNetwork: deployment.network,
  createClient: (network) =>
    new SuiGrpcClient({ network, baseUrl: TESTNET_FULLNODE_URL }),
});

declare module '@mysten/dapp-kit-core' {
  interface Register {
    dAppKit: typeof dAppKit;
  }
}
