# Turnstile frontend

Next.js + wagmi v2 + RainbowKit. Two panels, both talking to real Sepolia deployments of
[`TurnstileHook`](../src/TurnstileHook.sol) — see the [repo root README](../README.md) for what the
contract does and why.

- **Auction dashboard** — the production-tuned deployment (`K=300`). Live state, a bid panel.
- **Attack simulator** — a faster-tuned deployment (`K=5`) that walks through the rent-velocity
  throttle step by step: win the seat, win it again rapidly, watch a naive rebid revert, then
  watch the actual escalated bid succeed. Calls the real contract at every step.

## Running locally

```bash
pnpm install
cp .env.local.example .env.local   # public Sepolia RPC works out of the box
pnpm dev
```

Open [http://localhost:3000](http://localhost:3000).

`.env.local` holds two variables, both `NEXT_PUBLIC_`-prefixed (visible client-side, nothing
secret in either):

| Variable | Required | Notes |
|---|---|---|
| `NEXT_PUBLIC_SEPOLIA_RPC_URL` | Yes | A public endpoint works for the demo; use a dedicated one for reliability if you have one you're fine exposing publicly |
| `NEXT_PUBLIC_WALLETCONNECT_PROJECT_ID` | No | Free from [cloud.reown.com](https://cloud.reown.com), enables mobile wallet QR-connect. Without it, injected wallets (MetaMask, etc.) still work |

## Structure

- `src/lib/contracts.ts` — deployment addresses and ABI-adjacent config for both the main and
  demo deployments, plus `safeDeposit()`, a helper that always sizes a bid's deposit with real
  runway rather than the contract's bare `rent * K` minimum.
- `src/hooks/` — `useAuctionState`, `useBid`, `usePokeAuction`: the on-chain read/write logic.
- `src/components/` — `AuctionDashboard`, `BidPanel`, `AttackSimulator`, and shared UI.

## Deploying

Deploy from this directory (set the project's Root Directory to `frontend` if importing the whole
repo into Vercel or a similar host) with the same two environment variables above. Nothing in this
app needs a private key or server-side secret — everything reads the chain directly from the
browser.
