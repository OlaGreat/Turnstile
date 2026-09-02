"use client";

import { useMemo, useState } from "react";
import { useAccount } from "wagmi";
import { useAuctionState } from "@/hooks/useAuctionState";
import { useBid } from "@/hooks/useBid";
import { usePokeAuction } from "@/hooks/usePokeAuction";
import { formatToken, blocksToApproxDuration } from "@/lib/format";
import { DEMO_DEPLOYMENT, safeDeposit } from "@/lib/contracts";

const NO_MANAGER = "0x0000000000000000000000000000000000000000";

// "throttle-active" covers steps 3 and 4 together, deliberately: they used to be split into
// separate phases gated by a `naiveAttemptTried` flag that flipped the instant step 3's button
// was clicked, before the transaction even reached the wallet. That raced ahead of the actual
// on-chain result, hiding step 3's content (including its rejection message) the moment it was
// clicked, so the failure was never visible. Now both steps are simply available together once
// the real precondition (a repeat usurpation has happened) is true, and neither's visibility
// depends on whether the other has been attempted.
type Phase = "become-manager" | "usurp-rapidly" | "throttle-active";

export function AttackSimulator() {
  const { isConnected } = useAccount();
  const deployment = DEMO_DEPLOYMENT;
  const auction = useAuctionState(deployment);
  const bid = useBid(deployment);
  const poke = usePokeAuction(deployment);

  // tracked only for the step-3 checkmark/rejection message, never for hiding step 3 or 4
  const [naiveAttemptTried, setNaiveAttemptTried] = useState(false);

  const hasManager = auction.topBid.manager !== NO_MANAGER;
  const hasChallenger = auction.nextBid.manager !== NO_MANAGER;
  const blocksUntilActivation = hasChallenger && auction.nextActivationBlock > auction.blockNumber
    ? auction.nextActivationBlock - auction.blockNumber
    : 0n;
  const canActivateNow = hasChallenger && blocksUntilActivation === 0n;

  const phase: Phase = useMemo(() => {
    if (!hasManager) return "become-manager";
    if (auction.recentUsurpCount === 0) return "usurp-rapidly";
    return "throttle-active";
  }, [hasManager, auction.recentUsurpCount]);

  const naiveIncrement = auction.topBid.rent + (auction.topBid.rent * 1000n) / 10_000n; // the base +10% only

  // shared across all four steps: they all spend the same token via the same hook, so one
  // approval (sized generously in useBid) covers the whole sequence. Whichever button the user
  // clicks first while unapproved becomes the approval click; the others follow automatically
  // once bid.allowance updates.
  const needsApproval = bid.allowance === 0n;

  function attemptNaiveBid() {
    // writeContract surfaces failures asynchronously via bid.bidStatus.error, not a thrown
    // exception here — the revert (BidTooLow) shows up reactively once the wallet/node responds.
    bid.placeBid(naiveIncrement, safeDeposit(naiveIncrement, deployment.auctionParams.K), deployment.auctionParams.defaultFeeBps);
    setNaiveAttemptTried(true);
  }

  return (
    <section className="space-y-4 rounded-lg border border-amber-900/40 bg-amber-950/10 p-5">
      <div>
        <h2 className="text-sm font-medium text-amber-400">Attack simulator · {deployment.label}</h2>
        <p className="mt-1 text-xs text-neutral-500">
          Same mechanism as the main deployment, just tuned for a fast live demo: K={deployment.auctionParams.K.toString()} blocks
          (~{blocksToApproxDuration(deployment.auctionParams.K)}), cooldown={deployment.auctionParams.cooldownWindowBlocks.toString()} blocks.
          Walks through a rapid repeat-usurpation attempt and shows the throttle reject it.
        </p>
      </div>

      {!isConnected && <p className="text-sm text-neutral-500">Connect a wallet to run the simulator.</p>}

      {isConnected && (
        <ol className="space-y-3">
          <SimStep
            active={phase === "become-manager"}
            done={hasManager}
            title="1. Become manager"
            body="Bid to win the empty seat. No throttle applies yet, this is the first activation."
          >
            {!hasManager && !hasChallenger && (
              <ActionButton
                needsApproval={needsApproval}
                onApprove={() => bid.approve()}
                approvePending={bid.approveStatus.isPending || bid.approveStatus.receipt.isLoading}
                label={`Bid ${formatToken(auction.minRequiredRent)} ${deployment.tokenBSymbol}/block`}
                onAction={() => bid.placeBid(auction.minRequiredRent, safeDeposit(auction.minRequiredRent, deployment.auctionParams.K), deployment.auctionParams.defaultFeeBps)}
                pending={bid.bidStatus.isPending || bid.bidStatus.receipt.isLoading}
              />
            )}
          </SimStep>

          <SimStep
            active={phase === "usurp-rapidly"}
            done={auction.recentUsurpCount > 0}
            title="2. Usurp it again, rapidly"
            body="A second bid, well within the cooldown window. This one activates normally, but it's now the first 'rapid repeat', so the throttle starts counting."
          >
            {phase === "usurp-rapidly" && !hasChallenger && (
              <ActionButton
                needsApproval={needsApproval}
                onApprove={() => bid.approve()}
                approvePending={bid.approveStatus.isPending || bid.approveStatus.receipt.isLoading}
                label={`Bid ${formatToken(auction.minRequiredRent)} ${deployment.tokenBSymbol}/block`}
                onAction={() => bid.placeBid(auction.minRequiredRent, safeDeposit(auction.minRequiredRent, deployment.auctionParams.K), deployment.auctionParams.defaultFeeBps)}
                pending={bid.bidStatus.isPending || bid.bidStatus.receipt.isLoading}
              />
            )}
          </SimStep>

          <SimStep
            active={phase === "throttle-active" && auction.recentUsurpCount === 1}
            done={naiveAttemptTried && !!bid.bidStatus.error}
            title="3. Try the naive rebid (should fail)"
            body={`A third rapid attempt at just the standard +10% increment (${formatToken(naiveIncrement)} ${deployment.tokenBSymbol}/block), ignoring the throttle. This should get rejected.`}
          >
            {phase === "throttle-active" && !hasChallenger && (
              <div className="space-y-2">
                <ActionButton
                  needsApproval={needsApproval}
                  onApprove={() => bid.approve()}
                  approvePending={bid.approveStatus.isPending || bid.approveStatus.receipt.isLoading}
                  label="Attempt naive rebid"
                  onAction={attemptNaiveBid}
                  pending={bid.bidStatus.isPending || bid.bidStatus.receipt.isLoading}
                  variant="danger"
                />
                {bid.bidStatus.error && (
                  <p className="rounded border border-red-900 bg-red-950/40 px-3 py-2 text-xs text-red-400">
                    Rejected: {bid.bidStatus.error.message.split("\n")[0]}
                  </p>
                )}
              </div>
            )}
          </SimStep>

          <SimStep
            active={phase === "throttle-active" && auction.recentUsurpCount >= 1}
            done={auction.recentUsurpCount > 1}
            title="4. Bid the escalated amount (should succeed)"
            body="Same repeat-usurpation pattern, but at the throttle's actual required rent. This one goes through, at a real capital cost."
          >
            {phase === "throttle-active" && !hasChallenger && (
              <ActionButton
                needsApproval={needsApproval}
                onApprove={() => bid.approve()}
                approvePending={bid.approveStatus.isPending || bid.approveStatus.receipt.isLoading}
                label={`Bid ${formatToken(auction.minRequiredRent)} ${deployment.tokenBSymbol}/block (escalated)`}
                onAction={() => bid.placeBid(auction.minRequiredRent, safeDeposit(auction.minRequiredRent, deployment.auctionParams.K), deployment.auctionParams.defaultFeeBps)}
                pending={bid.bidStatus.isPending || bid.bidStatus.receipt.isLoading}
                variant="success"
              />
            )}
          </SimStep>
        </ol>
      )}

      {hasChallenger && (
        <div className="rounded-md border border-neutral-800 bg-neutral-950 px-3 py-2 text-xs text-neutral-400">
          Bid placed. Activates in {blocksToApproxDuration(blocksUntilActivation)} ({blocksUntilActivation.toString()} blocks).{" "}
          {canActivateNow && (
            <button onClick={() => poke.poke()} disabled={poke.isPending} className="ml-1 underline hover:text-neutral-200">
              {poke.isPending ? "activating..." : "activate now"}
            </button>
          )}
        </div>
      )}

      {auction.recentUsurpCount > 1 && (
        <p className="rounded-md border border-emerald-900 bg-emerald-950/30 px-3 py-2 text-xs text-emerald-400">
          Throttle proven: {auction.recentUsurpCount} rapid repeat usurpations recorded on-chain. The naive rebid was rejected; only the
          escalated one landed.
        </p>
      )}
    </section>
  );
}

function SimStep({
  active,
  done,
  title,
  body,
  children,
}: {
  active: boolean;
  done: boolean;
  title: string;
  body: string;
  children?: React.ReactNode;
}) {
  return (
    <li className={`rounded-md border p-3 ${done ? "border-emerald-900 bg-emerald-950/10" : active ? "border-neutral-700 bg-neutral-900" : "border-neutral-850 bg-neutral-950 opacity-50"}`}>
      <div className="flex items-center justify-between">
        <span className="text-sm font-medium text-neutral-200">{title}</span>
        {done && <span className="text-xs text-emerald-400">done</span>}
      </div>
      <p className="mt-1 text-xs text-neutral-500">{body}</p>
      {children && <div className="mt-2">{children}</div>}
    </li>
  );
}

/** Shows "Approve" if the shared allowance hasn't been granted yet, otherwise the real action.
 * Clicking either is the same slot — there's no separate up-front approval step to click through
 * first, matching how BidPanel's single button already behaves. */
function ActionButton({
  needsApproval,
  onApprove,
  approvePending,
  label,
  onAction,
  pending,
  variant = "default",
}: {
  needsApproval: boolean;
  onApprove: () => void;
  approvePending: boolean;
  label: string;
  onAction: () => void;
  pending: boolean;
  variant?: "default" | "danger" | "success";
}) {
  if (needsApproval) {
    return <SimBidButton label="Approve TSB-DEMO" onClick={onApprove} pending={approvePending} />;
  }
  return <SimBidButton label={label} onClick={onAction} pending={pending} variant={variant} />;
}

function SimBidButton({
  label,
  onClick,
  pending,
  variant = "default",
}: {
  label: string;
  onClick: () => void;
  pending: boolean;
  variant?: "default" | "danger" | "success";
}) {
  const colors =
    variant === "danger"
      ? "bg-red-500 text-red-950"
      : variant === "success"
        ? "bg-emerald-500 text-emerald-950"
        : "bg-neutral-100 text-neutral-900";
  return (
    <button onClick={onClick} disabled={pending} className={`rounded-md px-3 py-1.5 text-xs font-medium disabled:opacity-40 ${colors}`}>
      {pending ? "confirming..." : label}
    </button>
  );
}
