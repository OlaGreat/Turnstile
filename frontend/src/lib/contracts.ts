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
// rent and not one block more. With a small K, that leaves little to no buffer: any real
// transaction latency between actions (every click is its own block or more) can deplete the
// deposit and expire the manager mid-sequence, silently resetting the auction back to its empty
// starting state. Always providing at least this many blocks of runway, regardless of how small
// K is, avoids that without needing a larger K.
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
  hookAddress: "0x93793E341A1684d5be27db9ff503b9723F5DC181",
  tokenBAddress: "0x4ea9ce37983871227E2ceC5658101020519Ce86f",
  tokenAAddress: "0xDC751A845e37a949bC491C790CEE6C347E72e4b9",
  tokenBSymbol: "TSA-DEMO",
  tokenASymbol: "TSB-DEMO",
  modifyLiquidityRouterAddress: "0xBA471D09F78f401C6f065B7BC402D87ADe81183f",
  swapRouterAddress: "0x07cB1631861C8cf2A73F220818830A3B61edcf64",
  poolId: "0xba0f32b79c970a0d795811063c94a605d1724b61e96242761718911b09a1ac09",
  poolKey: {
    currency0: "0x4ea9ce37983871227E2ceC5658101020519Ce86f",
    currency1: "0xDC751A845e37a949bC491C790CEE6C347E72e4b9",
    fee: 0x800000,
    tickSpacing: 60,
    hooks: "0x93793E341A1684d5be27db9ff503b9723F5DC181",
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
