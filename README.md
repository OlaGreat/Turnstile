# Turnstile

A Uniswap v4 hook implementing **am-AMM** (Adams, Moallemi, Reynolds of Uniswap Labs, Robinson of
Paradigm — [*"am-AMM: An Auction-Managed Automated Market Maker"*](https://arxiv.org/abs/2403.03367),
arXiv:2403.03367) — an auction where the right to act as pool manager (set fees, capture
arbitrage) is sold each epoch, with proceeds flowing to LPs instead of validators.

The am-AMM paper's own Discussion section admits the manager's zero-spread trading position
"exacerbates the sandwich attack problem," and separately notes that sophisticated,
well-capitalized bidders are more likely to win repeatedly — but the paper leaves the mechanism
itself unimplemented, and even **BidDog**, the reference implementation the paper cites
([Bunniapp/biddog](https://github.com/Bunniapp/biddog)), has no protection against the same party
holding manager rights epoch after epoch.

Turnstile implements the auction as a working hook, then adds a **rent-velocity throttle**: the
minimum bid required to reclaim manager rights scales with how recently the position last changed
hands, independent of bidder identity. This targets the structural condition Macpherson's
independent auction/queueing theory ([*"Do backrun auctions protect traders?"*](https://arxiv.org/abs/2401.08302),
arXiv:2401.08302, Corollary 2.18) identifies as necessary for manipulation-free pricing — no party
holding consecutive privileged slots — while deliberately avoiding a naive address-based cooldown,
which the same paper's Remark 1.2 notes "would carry little water in practice" against
Sybil/collusion. Raising the capital cost of the attack pattern is the honest scope here, not a
claim of Sybil-proofness — nobody in this literature has solved that.

## Contents

- [How it works](#how-it-works)
- [Try it](#try-it)
- [Testing](#testing)
- [Honest scope and caveats](#honest-scope-and-caveats)
- [Deployed (Sepolia)](#deployed-sepolia)
- [Frontend](#frontend)
- [Partner integrations](#partner-integrations)
- [Theme](#theme)

## How it works

```
Bidders  ──bid / setFee / topUp / withdraw──▶  TurnstileHook  ──donate / take──▶  PoolManager  ──▶  LPs
                                              (BaseHook + AmAmmAuction)
Swappers ──────────────────────────────────▶  PoolManager  ──beforeSwap──▶  TurnstileHook applies
                                                                             the active manager's fee
```

- **`src/AmAmmAuction.sol`** — the auction mechanism: Harberger-lease bidding (continuous
  English auction on rent-per-block), a `K`-block delay before a winning bid activates, per-block
  rent accrual donated to LPs, and the rent-velocity escalation throttle
  (`_minRequiredRent`/`recentUsurpCount`) that is Turnstile's contribution on top of the paper's
  mechanism.
- **`src/TurnstileHook.sol`** — wires the auction into `beforeSwap`: applies the active manager's
  fee (or `defaultFee` if no manager is active), and implements the `unlock`/`unlockCallback`
  pattern so bidding and deposit management work as standalone calls, not just inside a swap.
- **`src/BaseHook.sol`** — a minimal `IHooks` base. The pinned version of `v4-periphery` no longer
  ships `BaseHook.sol`, so this is a from-scratch implementation of the standard pattern.

## Try it

The [`frontend/`](frontend) app has two panels, both talking to real Sepolia deployments, not a
simulation:

1. **Live auction dashboard** — the production-tuned deployment (`K=300`, ~1hr activation delay).
   Bid, watch the manager rotate, watch the throttle raise the floor.
2. **Attack simulator** — the same contract, deployed with faster timing (`K=5`, ~1min) purely so
   the full sequence is watchable in one sitting: win the seat, win it again rapidly (the throttle
   starts counting), attempt a naive third rebid at just the standard increment and watch it
   revert, then bid the actual escalated amount and watch it succeed.

See [Frontend](#frontend) below to run it locally.

## Testing

```bash
forge install
forge test          # 111 tests
forge coverage       # AmAmmAuction.sol: 100% lines/statements/branches/functions
                      # TurnstileHook.sol: 100% line coverage
```

111 tests, organized by concern rather than bundled into a handful of broad ones — every custom
error in `AmAmmAuction.sol` has its own dedicated revert test (happy path and sad path both), and
every access-control gate in `BaseHook.sol` is tested directly (call it without going through
`PoolManager`, confirm it fails closed):

| File | Covers |
|---|---|
| `BidValidation.t.sol` | Every revert in `bid()`, plus the matching boundary that should succeed |
| `FeeManagement.t.sol` | `setFee()`'s cap and manager-only gate |
| `DepositManagement.t.sol` | `topUpDeposit()`/`withdrawExcessDeposit()`, including the withdrawal floor at its exact boundary |
| `MinRequiredRentUnit.t.sol` | The escalation formula, concrete hand-checked values via a test harness |
| `AuctionLifecycle.t.sol` | Activation/expiry at exact block boundaries, same-block idempotency, the cooldown window's boundary |
| `HookAccessControl.t.sol` | `onlyPoolManager` on every entry point, the constructor's address validation, the exact declared permission set |
| `AuctionEdgeCases.t.sol` | Chained challenger outbids, a completely untouched pool, event payload correctness |
| `EscalationFuzz.t.sol` | Property tests across the rent-velocity formula |
| `MultiPoolIsolation.t.sol` | Bidding and escalation state proven independent across pools sharing a hook |
| `Reentrancy.t.sol` | A purpose-built malicious ERC-20; the attack class is blocked by PoolManager's own lock |
| `WithdrawalFee.t.sol` | LP withdrawal fee routing to the active manager |

**Known, named gap:** `TurnstileHook`'s `SettlementMismatch`/`DonateDeltaMismatch` guards (against
`PoolManager.donate`/`settle` returning something other than what was asked for) aren't exercised.
Reaching them needs either a mocked `PoolManager` or a fee-on-transfer `currency0` threaded through
the full pool/liquidity lifecycle — both risk destabilizing pool math they aren't actually testing,
for defensive assertions against a trusted dependency misbehaving. Left untested on purpose rather
than forced.

## Honest scope and caveats

- **Not Sybil-proof.** The throttle raises the cost of rapid repeat control; it does not detect
  or prevent coordination across distinct wallets. No mechanism in this literature does.
- **Formal grounding is qualitative, not a literal formula import.** Macpherson's zeta-function
  bound (Theorem 2.23) is derived for a single-block, i.i.d.-Bernoulli slot allocation model —
  not am-AMM's continuous multi-block Harberger lease. Turnstile cites the qualitative result
  (locally-free allocation ⟺ passthrough pricing) as grounding, not the specific formula, since
  applying it directly would be a mismatch between models.
- **Thin/illiquid pairs** may not attract enough bidders for the auction to be meaningfully
  competitive.
- **Rent is denominated in `currency0` only**, and native ETH is not supported as `currency0` in
  this build (bidders must post ERC-20 deposits).

## Deployed (Sepolia)

| Contract | Address |
|---|---|
| **TurnstileHook** (source-verified, production) | [`0x3862cA6804DFfc5399fC20Cf78ADb0b0C7768181`](https://sepolia.etherscan.io/address/0x3862cA6804DFfc5399fC20Cf78ADb0b0C7768181#code) |
| PoolManager (Uniswap, verified against on-chain bytecode selectors before use) | [`0xE03A1074c86CFeDd5C142C4F04F1a1536e203543`](https://sepolia.etherscan.io/address/0xE03A1074c86CFeDd5C142C4F04F1a1536e203543) |
| Demo Token A | [`0xDE8d74172b4A520053B552e3570a36555d6cfFb5`](https://sepolia.etherscan.io/address/0xDE8d74172b4A520053B552e3570a36555d6cfFb5) |
| Demo Token B | [`0x2d70FBB65D0489d774FEc7FC4FBce9443F0671cD`](https://sepolia.etherscan.io/address/0x2d70FBB65D0489d774FEc7FC4FBce9443F0671cD) |
| PoolModifyLiquidityTest | [`0x3C50b7FBDE19FF5e315388Cc25107076079353Fa`](https://sepolia.etherscan.io/address/0x3C50b7FBDE19FF5e315388Cc25107076079353Fa) |
| PoolSwapTest | [`0xB1efFDf9Fc7C6a893d3521ed240a3DfCeaed26AC`](https://sepolia.etherscan.io/address/0xB1efFDf9Fc7C6a893d3521ed240a3DfCeaed26AC) |
| Pool ID | `0xd2b17f6dd7b7b15518fa463f1b27e3a82f3789227b43f23c8fdefb579f87cce8` |

Deployed and seeded with liquidity via `script/Deploy.s.sol`:
```bash
forge script script/Deploy.s.sol:Deploy --rpc-url $SEPOLIA_RPC_URL --broadcast
```
Verified via:
```bash
forge verify-contract 0x3862cA6804DFfc5399fC20Cf78ADb0b0C7768181 \
  src/TurnstileHook.sol:TurnstileHook --chain sepolia --etherscan-api-key $ETHERSCAN_API_KEY \
  --constructor-args $(cast abi-encode "constructor(address,uint48,uint24,uint256,uint24,uint16)" \
  0xE03A1074c86CFeDd5C142C4F04F1a1536e203543 300 100000 600 3000 10) --watch
```

A second instance (`script/DeployDemo.s.sol`) is deployed at
[`0x93793E341A1684d5be27db9ff503b9723F5DC181`](https://sepolia.etherscan.io/address/0x93793E341A1684d5be27db9ff503b9723F5DC181#code)
with `K=5` instead of `K=300` — same contract, same guarantees, just fast enough for the frontend's
attack simulator to walk through live. Token symbols are suffixed `-DEMO` so the two are never
confused on Etherscan.

## Frontend

Next.js + wagmi v2 + RainbowKit, in [`frontend/`](frontend).

```bash
cd frontend
pnpm install
cp .env.local.example .env.local   # public Sepolia RPC works out of the box
pnpm dev
```

`NEXT_PUBLIC_WALLETCONNECT_PROJECT_ID` in `.env.local` is optional — a free ID from
[cloud.reown.com](https://cloud.reown.com) enables mobile wallet QR-connect; without it, injected
wallets (MetaMask, etc.) still work.

## Partner integrations

None. This submission stands on the Uniswap-native mechanism itself.

## Theme

Built for **UHI10: The Fair Flow Frontier — MEV protection and sustainable low-fee liquidity**.
