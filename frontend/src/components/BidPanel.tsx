"use client";

import { useState, useMemo, useEffect } from "react";
import { parseUnits } from "viem";
import { useAccount } from "wagmi";
import { useAuctionState } from "@/hooks/useAuctionState";
import { useBid } from "@/hooks/useBid";
import { formatToken } from "@/lib/format";
import { safeDeposit, type Deployment } from "@/lib/contracts";

export function BidPanel({ deployment }: { deployment: Deployment }) {
  const { isConnected } = useAccount();
  const auction = useAuctionState(deployment);
  const bid = useBid(deployment);
  const symbol = deployment.tokenBSymbol;

  const [rentInput, setRentInput] = useState("");
  const [feeInput, setFeeInput] = useState("0.30"); // percent string

  const rentWei = useMemo(() => {
    try {
      return rentInput ? parseUnits(rentInput, 18) : 0n;
    } catch {
      return 0n;
    }
  }, [rentInput]);

  const depositWei = safeDeposit(rentWei, deployment.auctionParams.K);
  // matches the blocks multiplier safeDeposit() actually used, for the explanatory text below
  const depositBlocks = deployment.auctionParams.K > 50n ? deployment.auctionParams.K : 50n;

  // fee input is a percentage string like "0.30" for 0.30%; v4 fee units are 1e6 = 100%,
  // so 0.30% = 3000. parseFloat("0.30") * 10_000 = 3000.
  const feeUnits = Math.round(parseFloat(feeInput || "0") * 10_000);

  const belowMinimum = rentWei > 0n && rentWei < auction.minRequiredRent;
  const aboveMaxFee = feeUnits > auction.maxFee;
  const canSubmit = isConnected && rentWei > 0n && !belowMinimum && !aboveMaxFee;

  const approvalNeeded = depositWei > 0n && bid.needsApproval(depositWei);

  // otherwise the old input value lingers and gets re-validated against the *new* minimum
  // (which the just-submitted bid itself raised), showing a confusing "below minimum" error
  // right next to the success message for a bid that already went through. This is a one-shot
  // reset triggered by an external event (the receipt flipping to confirmed), not a cascading
  // update loop, so a direct setState here is the intentional, safe case the lint rule allows for.
  useEffect(() => {
    if (bid.bidStatus.receipt.isSuccess) {
      // eslint-disable-next-line react-hooks/set-state-in-effect
      setRentInput("");
    }
  }, [bid.bidStatus.receipt.isSuccess]);

  return (
    <section className="space-y-4 rounded-lg border border-neutral-800 bg-neutral-900/50 p-5">
      <h2 className="text-sm font-medium text-neutral-400">Place a bid · {deployment.label}</h2>

      <div className="space-y-3">
        <label className="block text-sm">
          <span className="text-neutral-400">Rent per block ({symbol})</span>
          <input
            type="number"
            min="0"
            step="any"
            value={rentInput}
            onChange={(e) => setRentInput(e.target.value)}
            placeholder={formatToken(auction.minRequiredRent)}
            className="mt-1 w-full rounded-md border border-neutral-700 bg-neutral-950 px-3 py-2 text-neutral-100 outline-none focus:border-neutral-500"
          />
          <span className="mt-1 block text-xs text-neutral-500">
            Minimum right now: {formatToken(auction.minRequiredRent)} {symbol}/block
            {auction.recentUsurpCount > 0 ? ` (escalated by ${auction.recentUsurpCount} recent repeat usurpation${auction.recentUsurpCount === 1 ? "" : "s"})` : ""}
          </span>
        </label>

        <label className="block text-sm">
          <span className="text-neutral-400">Swap fee you&apos;ll set (%)</span>
          <input
            type="number"
            min="0"
            max={(auction.maxFee / 10_000).toString()}
            step="0.01"
            value={feeInput}
            onChange={(e) => setFeeInput(e.target.value)}
            className="mt-1 w-full rounded-md border border-neutral-700 bg-neutral-950 px-3 py-2 text-neutral-100 outline-none focus:border-neutral-500"
          />
          <span className="mt-1 block text-xs text-neutral-500">Cap: {(auction.maxFee / 10_000).toFixed(2)}%</span>
        </label>

        <div className="rounded-md border border-neutral-800 bg-neutral-950 px-3 py-2 text-xs text-neutral-500">
          Deposit required: {formatToken(depositWei)} {symbol} (rent × {depositBlocks.toString()} blocks
          {depositBlocks > deployment.auctionParams.K
            ? `, more than the ${deployment.auctionParams.K.toString()}-block minimum for runway against real transaction timing`
            : ""}
          )
        </div>

        {belowMinimum && <p className="text-xs text-red-400">Rent is below the current minimum required bid.</p>}
        {aboveMaxFee && <p className="text-xs text-red-400">Fee exceeds the {(auction.maxFee / 10_000).toFixed(2)}% cap.</p>}

        {!isConnected ? (
          <p className="text-sm text-neutral-500">Connect a wallet to bid.</p>
        ) : approvalNeeded ? (
          <button
            onClick={() => bid.approve()}
            disabled={!canSubmit || bid.approveStatus.isPending || bid.approveStatus.receipt.isLoading}
            className="w-full rounded-md bg-neutral-100 px-4 py-2 text-sm font-medium text-neutral-900 disabled:opacity-40"
          >
            {bid.approveStatus.isPending || bid.approveStatus.receipt.isLoading ? "Approving..." : `Approve ${symbol} deposit`}
          </button>
        ) : (
          <button
            onClick={() => bid.placeBid(rentWei, depositWei, feeUnits)}
            disabled={!canSubmit || bid.bidStatus.isPending || bid.bidStatus.receipt.isLoading}
            className="w-full rounded-md bg-emerald-500 px-4 py-2 text-sm font-medium text-neutral-950 disabled:opacity-40"
          >
            {bid.bidStatus.isPending || bid.bidStatus.receipt.isLoading ? "Bidding..." : "Place bid"}
          </button>
        )}

        {bid.bidStatus.receipt.isSuccess && (
          <p className="text-xs text-emerald-400">
            Bid submitted. It activates in {deployment.auctionParams.K.toString()} blocks once the delay elapses.
          </p>
        )}
        {bid.bidStatus.error && <p className="text-xs text-red-400">{bid.bidStatus.error.message.split("\n")[0]}</p>}
      </div>
    </section>
  );
}
