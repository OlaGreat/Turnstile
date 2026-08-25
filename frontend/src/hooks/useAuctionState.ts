"use client";

import { useEffect } from "react";
import { useReadContracts, useBlockNumber } from "wagmi";
import { turnstileHookAbi } from "@/lib/turnstileHookAbi";
import type { Deployment } from "@/lib/contracts";

export interface Bid {
  manager: `0x${string}`;
  rent: bigint;
  deposit: bigint;
  fee: number;
}

const EMPTY_BID: Bid = { manager: "0x0000000000000000000000000000000000000000", rent: 0n, deposit: 0n, fee: 0 };

/** Polls a deployment's on-chain auction state for its pool, refetching on every new block. */
export function useAuctionState(deployment: Deployment) {
  const hookContract = { address: deployment.hookAddress, abi: turnstileHookAbi } as const;
  const { data: blockNumber } = useBlockNumber({ watch: true });

  const { data, isLoading, refetch } = useReadContracts({
    contracts: [
      { ...hookContract, functionName: "topBid", args: [deployment.poolId] },
      { ...hookContract, functionName: "nextBid", args: [deployment.poolId] },
      { ...hookContract, functionName: "recentUsurpCount", args: [deployment.poolId] },
      { ...hookContract, functionName: "nextActivationBlock", args: [deployment.poolId] },
      { ...hookContract, functionName: "lastUsurpBlock", args: [deployment.poolId] },
      { ...hookContract, functionName: "minRequiredRent", args: [deployment.poolKey] },
      { ...hookContract, functionName: "K" },
      { ...hookContract, functionName: "cooldownWindow" },
      { ...hookContract, functionName: "defaultFee" },
      { ...hookContract, functionName: "maxFee" },
    ],
  });

  // re-run whenever a new block lands, so the dashboard stays live without manual refresh
  useEffect(() => {
    if (blockNumber !== undefined) refetch();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [blockNumber]);

  const [topBidRes, nextBidRes, usurpCountRes, activationBlockRes, lastUsurpRes, minRentRes, kRes, cooldownRes, defaultFeeRes, maxFeeRes] =
    data ?? [];

  const toBid = (v: typeof topBidRes): Bid =>
    v?.status === "success" && v.result
      ? { manager: v.result[0], rent: v.result[1], deposit: v.result[2], fee: v.result[3] }
      : EMPTY_BID;

  return {
    blockNumber: blockNumber ?? 0n,
    topBid: toBid(topBidRes),
    nextBid: toBid(nextBidRes),
    recentUsurpCount: usurpCountRes?.status === "success" ? usurpCountRes.result : 0,
    // viem/abitype resolves uint48 (K, these block numbers) to `number`, not `bigint` — coerced
    // here so callers can uniformly do bigint arithmetic against `blockNumber` without every
    // component having to know that abitype detail.
    nextActivationBlock: activationBlockRes?.status === "success" ? BigInt(activationBlockRes.result) : 0n,
    lastUsurpBlock: lastUsurpRes?.status === "success" ? BigInt(lastUsurpRes.result) : 0n,
    minRequiredRent: minRentRes?.status === "success" ? minRentRes.result : 1n,
    K: kRes?.status === "success" ? BigInt(kRes.result) : 0n,
    cooldownWindow: cooldownRes?.status === "success" ? cooldownRes.result : 0n,
    defaultFee: defaultFeeRes?.status === "success" ? defaultFeeRes.result : 0,
    maxFee: maxFeeRes?.status === "success" ? maxFeeRes.result : 0,
    isLoading,
    refetch,
  };
}
