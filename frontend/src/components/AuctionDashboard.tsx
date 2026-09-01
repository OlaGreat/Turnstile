"use client";

import { useAuctionState } from "@/hooks/useAuctionState";
import { StatCard } from "./StatCard";
import { formatToken, formatFeeBps, shortenAddress, blocksToApproxDuration, EMPTY_VALUE } from "@/lib/format";
import type { Deployment } from "@/lib/contracts";

const NO_MANAGER = "0x0000000000000000000000000000000000000000";

export function AuctionDashboard({ deployment }: { deployment: Deployment }) {
  const state = useAuctionState(deployment);
  const symbol = deployment.tokenBSymbol;

  const hasManager = state.topBid.manager !== NO_MANAGER;
  const hasChallenger = state.nextBid.manager !== NO_MANAGER;
  const blocksUntilActivation = hasChallenger && state.nextActivationBlock > state.blockNumber
    ? state.nextActivationBlock - state.blockNumber
    : 0n;
  const blocksSinceLastUsurp = state.lastUsurpBlock > 0n ? state.blockNumber - state.lastUsurpBlock : null;
  const withinCooldown = blocksSinceLastUsurp !== null && blocksSinceLastUsurp <= state.cooldownWindow;

  return (
    <section className="space-y-4">
      <div className="flex items-baseline justify-between">
        <h2 className="text-sm font-medium text-neutral-400">Auction state · {deployment.label}</h2>
        <span className="text-xs text-neutral-600">block {state.blockNumber.toString()}</span>
      </div>

      <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
        <StatCard
          label="Active manager"
          value={hasManager ? shortenAddress(state.topBid.manager) : "None"}
          sub={hasManager ? `fee ${formatFeeBps(state.topBid.fee)}` : `default fee ${formatFeeBps(state.defaultFee)} applies`}
        />
        <StatCard
          label="Manager deposit left"
          value={hasManager ? `${formatToken(state.topBid.deposit)} ${symbol}` : EMPTY_VALUE}
          sub={hasManager ? `rent ${formatToken(state.topBid.rent)} ${symbol}/block` : undefined}
        />
        <StatCard
          label="Pending challenger"
          value={hasChallenger ? shortenAddress(state.nextBid.manager) : "None"}
          sub={hasChallenger ? `rent ${formatToken(state.nextBid.rent)} ${symbol}/block` : undefined}
        />
        <StatCard
          label="Activates in"
          value={hasChallenger ? blocksToApproxDuration(blocksUntilActivation) : EMPTY_VALUE}
          sub={hasChallenger ? `${blocksUntilActivation.toString()} blocks` : undefined}
        />
      </div>

      <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
        <StatCard
          label="Recent rapid usurpations"
          value={state.recentUsurpCount.toString()}
          sub={withinCooldown ? "throttle is active" : "cooled down"}
        />
        <StatCard
          label="Min rent to bid now"
          value={`${formatToken(state.minRequiredRent)} ${symbol}`}
          sub={
            state.recentUsurpCount > 0 && withinCooldown
              ? `escalated by ${state.recentUsurpCount} repeat${state.recentUsurpCount === 1 ? "" : "s"}`
              : "base +10% increment"
          }
        />
        <StatCard label="Activation delay (K)" value={`${state.K.toString()} blocks`} sub={blocksToApproxDuration(state.K)} />
        <StatCard label="Cooldown window" value={`${state.cooldownWindow.toString()} blocks`} sub={blocksToApproxDuration(state.cooldownWindow)} />
      </div>
    </section>
  );
}
