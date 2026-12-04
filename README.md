# Reactive Stop-Loss / Take-Profit Guard

**Reactive Omni Buildathon — Track: Every Second Counts**

An on-chain guard that watches a DEX pool's price on **Base Sepolia** and, the moment the price
crosses a stop-loss or take-profit threshold, **automatically sells the protected position** —
no user transaction, no off-chain keeper bot, no polling loop. The watcher is a
**Reactive Smart Contract (RSC)** on **Lasna testnet**; the sell executes on Base Sepolia through
the Reactive Network callback proxy.

## How it works

```
Base Sepolia                     Lasna (Reactive)                  Base Sepolia
┌──────────────┐   Swap event    ┌────────────────────┐  callback  ┌────────────────┐
│  MockPool    │ ──────────────▶ │ PriceGuardReactive │ ─────────▶ │ StopLossGuard  │
│  (price src) │  (price after)  │ checks thresholds  │  via proxy │ sells position │
└──────────────┘                 └────────────────────┘            └────────────────┘
```

1. `MockPool.swapAForB/swapBForA` emits `Swap(trader, aToB, amountIn, amountOut, priceAfterX1e18)`.
2. `PriceGuardReactive` (Lasna) is subscribed to that event (`SYSTEM.subscribe`). Its `react()`
   decodes the new price and compares it with the thresholds (stop-loss 800, take-profit 1200
   mUSDC per mWETH in the demo). On a breach it calls
   `SYSTEM.requestCallbackV_1_0(...)` — one-shot per direction until re-armed.
3. Reactive Network delivers the callback on Base Sepolia through the callback proxy
   (`0x476F44b11F5C942c58f4c8E3d0300E5710743585`). `StopLossGuard.onPriceBreach` authenticates it
   twice (`onlyServiceProvider` = the proxy called; `onlyCallbackSender` = the payload's injected
   sender is our RSC) and sells the entire protected position into the pool, emitting
   `GuardExecuted`.

## Measured full-loop latency

> Measured in the live runs of 2026-11-26 (origin block timestamp → callback block timestamp,
> both on Base Sepolia; Lasna reactive-tx timestamp shown for the breakdown). Full data:
> `evidence/evidence.md`.

| Run | Origin event (Base) | Reactive tx (Lasna) | Callback executed (Base) | Full loop |
|-----|--------------------|---------------------|--------------------------|-----------|
| Stop-loss   | `0xd24b4ac0…5c623fec` · block 63708042 · 03:24:37 UTC | `0x4bf37a4e…0227c813` · block 9266663 · 03:24:36 UTC (−1s cross-chain clock skew) | `0xef1b07a1…893d91127` · block 63708048 · 03:24:38 UTC | **1 second** |
| Take-profit | `0x3083e602…58f101be` · block 63708304 · 03:25:29 UTC | `0x1a995f43…6798ee30e9` · block 9266712 · 03:25:29 UTC | `0xed27764f…90722d0f2b0` · block 63708312 · 03:25:31 UTC | **2 seconds** |

Full (untruncated) hashes and the funding trail are in `evidence/evidence.md`. Both runs sold the
guard's entire 10 mWETH position (guard `executions` counter 0 → 1 → 2).

## Deployed contracts

| Contract | Chain | Address |
|----------|-------|---------|
| MockERC20 mWETH (risk asset) | Base Sepolia (84532) | `0x00f13b2cacf586093dbf38aef005dc5884c235f1` |
| MockERC20 mUSDC (quote asset) | Base Sepolia (84532) | `0x2b292c612a13620e11cbfcbf863b2330b64bedc2` |
| MockPool | Base Sepolia (84532) | `0x01b8ef233522d191826cfbe9951cba545915d67d` |
| PriceGuardReactive (RSC) | Lasna (5318007) | `0xd82c8a64d3294b3f44c22da72757d91798dfbb3a` |
| StopLossGuard | Base Sepolia (84532) | `0x39cf24413b3e02e09d0d9b68c7b5a6e15c050044` |

Explorers: https://sepolia.basescan.org · https://lasna.reactscan.net

## What's real, what's mock (honesty note)

- **Real:** the entire reactive loop — cross-chain event subscription, on-chain threshold logic
  in the RSC, callback delivery by Reactive Network through the official proxy, authenticated
  execution on the destination chain. All hashes in `evidence/` are live testnet transactions.
- **Mock:** the traded assets and the pool. Base Sepolia has no canonical Reactive-ready DEX pair
  for this demo, so `MockERC20`/`MockPool` stand in for a real ERC-20 pair and a Uniswap-style
  pool. The pool implements genuine constant-product pricing and its `Swap` event carries the
  post-trade price exactly like a real pool's would; pointing the RSC at a real pool only changes
  the subscribed address/topic and the price decoding.

## Repository layout

- `src/MockERC20.sol` — minimal ERC-20 (testnet stand-in asset)
- `src/MockPool.sol` — constant-product pool; emits the price-bearing `Swap` event
- `src/PriceGuardReactive.sol` — the RSC (Lasna): subscription, threshold logic, callback requests
- `src/StopLossGuard.sol` — destination guard (Base Sepolia): authenticated callback, executes the sell
- `lib/reactive-lib/` — official Reactive Omni library (`reactive-lib-omni`), used as a dependency
- `deploy.sh` — phased deployment + demo runbook (`fund|base|reactive|guard|trigger-sl|trigger-tp|evidence`)
- `evidence/` — tx hashes, block timestamps, latency measurements

## Funding (testnet only)

1. Get Sepolia ETH from any faucet (e.g. Google Cloud Web3 faucet).
2. `./deploy.sh fund` — swaps 0.04 Sepolia ETH for 4 lREACT via the official faucet contract
   (`0x9b9BB25f1A81078C544C829c5EB7822d747Cf434`, 1 ETH → 100 lREACT) and bridges 0.012 ETH to
   Base Sepolia via L1StandardBridge (`0xfd0Bf71F60660E2f608ed56e1659C450eB113120`).
3. `./deploy.sh base && ./deploy.sh reactive && ./deploy.sh guard` — deploy & wire everything.
4. `./deploy.sh trigger-sl` / `./deploy.sh trigger-tp` — run the two live demos.

Economics per the Reactive docs: the RSC pays for its reactive transactions in lREACT from its own
balance (funded with 3 lREACT at deployment); callbacks are billed to the destination contract in
Base Sepolia ETH (funded with 0.008 ETH at deployment).

## Networks

| Network | Chain ID | RPC | System contract / proxy |
|---------|----------|-----|-------------------------|
| Reactive Lasna | 5318007 | https://lasna-rpc.rnk.dev/ | System `0x8888888888888888888888888888888888888888` |
| Base Sepolia | 84532 | https://sepolia.base.org | Callback proxy `0x476F44b11F5C942c58f4c8E3d0300E5710743585` |
| Ethereum Sepolia | 11155111 | https://ethereum-sepolia-rpc.publicnode.com | lREACT faucet (above) |

## License

MIT (the vendored `lib/reactive-lib` retains its own UNLICENSED header from the upstream repo).
