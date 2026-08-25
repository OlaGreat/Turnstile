"use client";

import { useWriteContract, useWaitForTransactionReceipt } from "wagmi";
import { turnstileHookAbi } from "@/lib/turnstileHookAbi";
import type { Deployment } from "@/lib/contracts";

/** Forces the auction to process a pending activation/rent accrual without waiting for a swap. */
export function usePokeAuction(deployment: Deployment) {
  const write = useWriteContract();
  const receipt = useWaitForTransactionReceipt({ hash: write.data });

  function poke() {
    write.writeContract({
      address: deployment.hookAddress,
      abi: turnstileHookAbi,
      functionName: "pokeAuction",
      args: [deployment.poolKey],
    });
  }

  return { poke, ...write, receipt };
}
