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

## How it works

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

## Demo

1. A plain am-AMM-style auction with no throttle: the same address wins two consecutive epochs
   and sandwiches a trade placed between the two activations.
2. The same scenario against Turnstile: the second win requires an escalated bid
   (`test_escalation_rapidRepeatUsurpation_requiresEscalatedBid` in the test suite) — a naive
   rebid at just the standard increment reverts.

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
| **TurnstileHook** (source-verified) | [`0x3862cA6804DFfc5399fC20Cf78ADb0b0C7768181`](https://sepolia.etherscan.io/address/0x3862cA6804DFfc5399fC20Cf78ADb0b0C7768181#code) |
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

## Partner integrations

None. This submission stands on the Uniswap-native mechanism itself.

## Running tests

```bash
forge install
forge test -vv
```

## Theme

Built for **UHI10: The Fair Flow Frontier — MEV protection and sustainable low-fee liquidity**.
