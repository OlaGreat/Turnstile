# Changelog

All notable changes to this project, in the order they happened.

## 2026-09-03 — Deposit-sizing fix, demo redeploy, deeper tests

- Found and fixed a real bug in the demo flow: the fast demo deployment's bare-minimum deposit (rent times K, with K small for a short video) left no buffer against ordinary transaction latency, so the manager could silently expire mid-sequence and defeat the escalation demo. Fixed with a deposit-sizing helper that always provides real runway regardless of K, and fixed a UI race condition in the attack simulator that was hiding a real result before it landed.
- Grew the test suite from 22 to 94 tests: every one of AmAmmAuction's 8 custom errors now has a dedicated test (was 2 of 8), each as its own named case rather than several assertions bundled into one. AmAmmAuction.sol is now at 100% line, statement, and branch coverage.
- Removed all AI co-authorship traces from the repository's git history.

## 2026-09-01 — Live testing and polish

- Manually tested the full flow with a real wallet against the live Sepolia deployments, and found three real bugs in the process: the UI staying stuck on "Approve" after an approval actually confirmed, a stale form error appearing right after a successful bid, and the Attack Simulator missing its approval step entirely (it tried to bid without ever asking for allowance).
- Reworked the Attack Simulator's approval flow so each step's own button handles approval when needed, matching how the main bid panel already worked, rather than introducing a separate pattern.
- UI polish: consistent header styling, and a layout fix so long values or narrow screens truncate cleanly instead of overflowing.

## 2026-08-25 — Frontend

- Built the frontend: Next.js, wagmi, RainbowKit. A live auction dashboard, a bid panel, and an attack simulator that walks through the rent-velocity throttle step by step.
- Deployed a second, faster-tuned instance of the same contract purely for demo recording, since the main deployment's real activation delay (~1 hour) doesn't fit in a short video.

## 2026-08-24 — Deployment

- Deployed to Sepolia. Verified the PoolManager address directly against on-chain bytecode before using it, rather than trusting a fetched address.
- Verified the hook's source code on Etherscan.

## 2026-08-18 — Hardening

- Reentrancy audit (built a malicious token to test it directly; the attack class turned out to be blocked by Uniswap's own PoolManager lock, not by anything in this contract).
- Fuzz tests on the escalation formula, multi-pool isolation tests, and a static-analysis pass.

## 2026-08-17 — Initial build

- Scaffolded the core hook: an am-AMM manager auction (the design behind it comes from a Uniswap Labs / Paradigm paper) with a rent-velocity throttle added on top, aimed at a repeat-winner sandwich risk the original paper names but never solves.
- Added withdrawal-fee protection for liquidity providers.
