import { formatUnits } from "viem";

/** Shown wherever a value is legitimately absent (no manager, no challenger yet, etc.). */
export const EMPTY_VALUE = "-";

export function formatToken(amount: bigint, decimals = 18, maxDecimals = 4): string {
  const formatted = formatUnits(amount, decimals);
  const [whole, frac] = formatted.split(".");
  if (!frac) return whole;
  return `${whole}.${frac.slice(0, maxDecimals)}`;
}

/** v4 fee units are 1e6 = 100% (e.g. 3000 = 0.30%). */
export function formatFeeBps(fee: number): string {
  return `${(fee / 10_000).toFixed(2)}%`;
}

export function shortenAddress(addr: string): string {
  if (addr === "0x0000000000000000000000000000000000000000") return EMPTY_VALUE;
  return `${addr.slice(0, 6)}...${addr.slice(-4)}`;
}

export function blocksToApproxDuration(blocks: bigint, blockTimeSeconds = 12): string {
  const totalSeconds = Number(blocks) * blockTimeSeconds;
  if (totalSeconds < 60) return `~${totalSeconds}s`;
  if (totalSeconds < 3600) return `~${Math.round(totalSeconds / 60)}m`;
  return `~${(totalSeconds / 3600).toFixed(1)}h`;
}
