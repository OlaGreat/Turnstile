import { sepolia } from "wagmi/chains";

export const POOL_MANAGER_ADDRESS = "0xE03A1074c86CFeDd5C142C4F04F1a1536e203543" as const;

export interface Deployment {
  label: string;
  hookAddress: `0x${string}`;
  tokenAAddress: `0x${string}`; // currency1
  tokenBAddress: `0x${string}`; // currency0, rent-denominated
  tokenASymbol: string;
  tokenBSymbol: string;
  modifyLiquidityRouterAddress: `0x${string}`;
  swapRouterAddress: `0x${string}`;
  poolId: `0x${string}`;
  poolKey: {
    currency0: `0x${string}`;
    currency1: `0x${string}`;
    fee: number;
    tickSpacing: number;
    hooks: `0x${string}`;
  };
  auctionParams: {
    K: bigint; // activation delay, in blocks
    maxFeeBps: number; // manager fee cap, in v4's 1e6 units
    cooldownWindowBlocks: bigint; // blocks within which a repeat usurpation is "rapid"
    defaultFeeBps: number; // applies while no manager is active
    withdrawalFeeBps: number; // paid to the active manager on LP removal
  };
}

// The contract only requires deposit >= rent * K, but that's exactly enough to cover K blocks of
// rent and not one block more. On a fast demo deployment (K=1), that leaves zero buffer: any real
// transaction latency between actions (every click is its own block or more) fully depletes the
// deposit and expires the manager mid-sequence, silently resetting the auction back to its empty
// starting state and defeating the whole demo. Always providing at least this many blocks of
// runway, regardless of how small K is, avoids that without needing a different K.
const MIN_SAFE_DEPOSIT_BLOCKS = 50n;

export function safeDeposit(rent: bigint, K: bigint): bigint {
  const blocks = K > MIN_SAFE_DEPOSIT_BLOCKS ? K : MIN_SAFE_DEPOSIT_BLOCKS;
  return rent * blocks;
}

// The canonical submission deployment (script/Deploy.s.sol) — production-realistic parameters.
// See the repo README for PoolManager verification details.
export const MAIN_DEPLOYMENT: Deployment = {
  label: "Main (production-tuned)",
  hookAddress: "0x3862cA6804DFfc5399fC20Cf78ADb0b0C7768181",
  tokenBAddress: "0x2d70FBB65D0489d774FEc7FC4FBce9443F0671cD",
  tokenAAddress: "0xDE8d74172b4A520053B552e3570a36555d6cfFb5",
  tokenBSymbol: "TSB",
  tokenASymbol: "TSA",
  modifyLiquidityRouterAddress: "0x3C50b7FBDE19FF5e315388Cc25107076079353Fa",
  swapRouterAddress: "0xB1efFDf9Fc7C6a893d3521ed240a3DfCeaed26AC",
  poolId: "0xd2b17f6dd7b7b15518fa463f1b27e3a82f3789227b43f23c8fdefb579f87cce8",
  poolKey: {
    currency0: "0x2d70FBB65D0489d774FEc7FC4FBce9443F0671cD",
    currency1: "0xDE8d74172b4A520053B552e3570a36555d6cfFb5",
    fee: 0x800000, // LPFeeLibrary.DYNAMIC_FEE_FLAG
    tickSpacing: 60,
    hooks: "0x3862cA6804DFfc5399fC20Cf78ADb0b0C7768181",
  },
  auctionParams: {
    K: 300n,
    maxFeeBps: 100_000,
    cooldownWindowBlocks: 600n,
    defaultFeeBps: 3000,
    withdrawalFeeBps: 10,
  },
};

// A SEPARATE deployment (script/DeployDemo.s.sol) tuned for live demo recording: K=5 blocks
// (~1min) and a 20-block (~4min) cooldown window, instead of the ~1hr/~2hr production values
// above, so the full "usurp, usurp again rapidly, get throttled" sequence fits in a couple of
// real minutes. Same contract code, same on-chain guarantees — just faster to demo. Redeployed
// fresh here to pick up the safeDeposit() fix and clear leftover state from earlier live testing.
export const DEMO_DEPLOYMENT: Deployment = {
  label: "Demo (fast, K=5)",
  hookAddress: "0xB060e9F82697d7e8A0641899B4E181B5A7F38181",
  tokenBAddress: "0x8a15e689c082d2FA07d3258FeC2ab5a85138172e",
  tokenAAddress: "0xE0281802CEdAAddF77A429A2c3cFA7a6942d394E",
  tokenBSymbol: "TSB-DEMO",
  tokenASymbol: "TSA-DEMO",
  modifyLiquidityRouterAddress: "0x617adD34Fbe8Ed4326019B00741D02f7a7D85040",
  swapRouterAddress: "0x4241055B6e89fF1cA209fFe6bdF27E701Aba683b",
  poolId: "0x602a3b7a3658b887deea33475b068c760c732f35e9a84d1df4c5e4061c2972d9",
  poolKey: {
    currency0: "0x8a15e689c082d2FA07d3258FeC2ab5a85138172e",
    currency1: "0xE0281802CEdAAddF77A429A2c3cFA7a6942d394E",
    fee: 0x800000,
    tickSpacing: 60,
    hooks: "0xB060e9F82697d7e8A0641899B4E181B5A7F38181",
  },
  auctionParams: {
    K: 5n,
    maxFeeBps: 100_000,
    cooldownWindowBlocks: 20n,
    defaultFeeBps: 3000,
    withdrawalFeeBps: 10,
  },
};

export const CHAIN = sepolia;
export const SEPOLIA_BLOCK_TIME_SECONDS = 12;
