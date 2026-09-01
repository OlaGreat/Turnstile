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

  function approve(depositAmount: bigint) {
    approveWrite.writeContract({
      address: deployment.tokenBAddress,
      abi: erc20Abi,
      functionName: "approve",
      args: [deployment.hookAddress, depositAmount],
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
