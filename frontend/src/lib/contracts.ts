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

// A SEPARATE deployment (script/DeployDemo.s.sol) tuned for live demo recording: K=1 block
// (~12s, the practical minimum) and a 30-block (~6min) cooldown window, instead of the ~1hr/~2hr
// production values above, so the full "usurp, usurp again rapidly, get throttled" sequence fits
// comfortably in a short video with room to narrate each step. Same contract code, same
// on-chain guarantees, just faster to demo. This is the fourth such deployment (see CHANGELOG);
// the earlier three are superseded (a UI race-condition fix, then a discovery that K=1's
// bare-minimum deposit gets consumed by ordinary transaction latency and expires the manager
// mid-sequence, fixed by safeDeposit() providing real runway) but still reachable on-chain if
// ever needed for reference. This one has been driven through the full 4-step sequence via cast,
// with deliberate ~40s gaps between actions, and verified correct end to end before handing back
// for a live recording.
export const DEMO_DEPLOYMENT: Deployment = {
  label: "Demo (fast, K=1)",
  hookAddress: "0x91D3aefe0A9C722B87869d26fc896438300d8181",
  tokenBAddress: "0x40BBa18696a8FFfF18bAA357FF27257D634de857",
  tokenAAddress: "0xc1f34Fc06527b708bEC311Ab06f7AD37384d16Dd",
  tokenBSymbol: "TSB-DEMO",
  tokenASymbol: "TSA-DEMO",
  modifyLiquidityRouterAddress: "0xB4C3f980A5a4d96A49c1D740E00269675844182C",
  swapRouterAddress: "0x3CCD928a19bd50ec0295d6b1aFeAF48CB4E5BFD6",
  poolId: "0xbc033254d588ef97520084e532834410c993d2ddd1886362c13938a6dddf2cc4",
  poolKey: {
    currency0: "0x40BBa18696a8FFfF18bAA357FF27257D634de857",
    currency1: "0xc1f34Fc06527b708bEC311Ab06f7AD37384d16Dd",
    fee: 0x800000,
    tickSpacing: 60,
    hooks: "0x91D3aefe0A9C722B87869d26fc896438300d8181",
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
