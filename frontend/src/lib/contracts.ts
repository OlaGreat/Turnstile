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

// A SEPARATE deployment (script/DeployDemo.s.sol) tuned for live demo recording: K=1 block
// (~12s, the practical minimum) and a 30-block (~6min) cooldown window, instead of the ~1hr/~2hr
// production values above, so the full "usurp, usurp again rapidly, get throttled" sequence fits
// comfortably in a short video with room to narrate each step. Same contract code, same
// on-chain guarantees, just faster to demo. This is the third such deployment (see CHANGELOG);
// the earlier two are superseded (one after a UI race-condition fix, one after this frontend fix)
// but still reachable on-chain if ever needed for reference.
export const DEMO_DEPLOYMENT: Deployment = {
  label: "Demo (fast, K=1)",
  hookAddress: "0x8DDa336667189A25Fa5434984c1e1Bac4eDEc181",
  tokenBAddress: "0x3Ca2132ed76B1e0d177A8faa329081F7b7Fd69Da",
  tokenAAddress: "0xf71c6C0a995378C0B2A147C1Dc22a54AF40aFf24",
  tokenBSymbol: "TSB-DEMO",
  tokenASymbol: "TSA-DEMO",
  modifyLiquidityRouterAddress: "0x21A28D728a733149852aA12f0165E644f4B3aa06",
  swapRouterAddress: "0x7166ba11B707e35C9591764850aE61c0477dc1B7",
  poolId: "0x6ce9e08eda37d8cc1021f362f80f59da478d88c532f6dac87324308a2dc8347e",
  poolKey: {
    currency0: "0x3Ca2132ed76B1e0d177A8faa329081F7b7Fd69Da",
    currency1: "0xf71c6C0a995378C0B2A147C1Dc22a54AF40aFf24",
    fee: 0x800000,
    tickSpacing: 60,
    hooks: "0x8DDa336667189A25Fa5434984c1e1Bac4eDEc181",
  },
  auctionParams: {
    K: 1n,
    maxFeeBps: 100_000,
    cooldownWindowBlocks: 30n,
    defaultFeeBps: 3000,
    withdrawalFeeBps: 10,
  },
};

export const CHAIN = sepolia;
export const SEPOLIA_BLOCK_TIME_SECONDS = 12;
