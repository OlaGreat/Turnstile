"use client";

import { useEffect } from "react";
import { useAccount, useReadContract, useWriteContract, useWaitForTransactionReceipt } from "wagmi";
import { turnstileHookAbi } from "@/lib/turnstileHookAbi";
import { erc20Abi } from "@/lib/erc20Abi";
import type { Deployment } from "@/lib/contracts";

/**
 * Approve-then-bid flow against a deployment's hook. Deposit is always rent * K (the minimum),
 * denominated in currency0 (token B). Exposes enough state for a UI to show "needs approval" vs
 * "ready to bid" without the caller having to re-derive allowance logic itself.
 */
export function useBid(deployment: Deployment) {
  const { address } = useAccount();

  const { data: allowance, refetch: refetchAllowance } = useReadContract({
    address: deployment.tokenBAddress,
    abi: erc20Abi,
    functionName: "allowance",
    args: address ? [address, deployment.hookAddress] : undefined,
    query: { enabled: !!address },
  });

  const approveWrite = useWriteContract();
  const approveReceipt = useWaitForTransactionReceipt({ hash: approveWrite.data });

  const bidWrite = useWriteContract();
  const bidReceipt = useWaitForTransactionReceipt({ hash: bidWrite.data });

  // without this, the UI stays stuck on "Approve" after the approval tx confirms — allowance
  // was never re-read, so needsApproval() keeps returning true against stale data
  useEffect(() => {
    if (approveReceipt.isSuccess) refetchAllowance();
  }, [approveReceipt.isSuccess, refetchAllowance]);

  function needsApproval(depositAmount: bigint): boolean {
    return (allowance ?? 0n) < depositAmount;
  }

  // approves a large fixed amount rather than the exact deposit needed right now: the Attack
  // Simulator places several escalating-size bids in sequence, and requiring a fresh approval
  // before every single one would add avoidable friction (and failure points) to a live demo.
  // One approval covers the whole flow.
  function approve() {
    approveWrite.writeContract({
      address: deployment.tokenBAddress,
      abi: erc20Abi,
      functionName: "approve",
      args: [deployment.hookAddress, 2n ** 128n - 1n], // max uint128, matching the contract's deposit field width
    });
  }

  function placeBid(rent: bigint, deposit: bigint, feeBps: number) {
    bidWrite.writeContract({
      address: deployment.hookAddress,
      abi: turnstileHookAbi,
      functionName: "bid",
      args: [deployment.poolKey, rent, deposit, feeBps],
    });
  }

  return {
    allowance: allowance ?? 0n,
    needsApproval,
    approve,
    approveStatus: { ...approveWrite, receipt: approveReceipt },
    placeBid,
    bidStatus: { ...bidWrite, receipt: bidReceipt },
    refetchAllowance,
  };
}
