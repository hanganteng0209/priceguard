# Evidence — Reactive Stop-Loss / Take-Profit Guard (live testnet runs, 2026-11-26)

All hashes verified on-chain via cast (block numbers + block timestamps read directly from
Base Sepolia and Lasna RPCs). Latency = origin block timestamp → execution block timestamp.

## Deployed contracts
- Mock token A (mWETH), Base Sepolia: `0x00f13b2cacf586093dbf38aef005dc5884c235f1`
- Mock token B (mUSDC), Base Sepolia: `0x2b292c612a13620e11cbfcbf863b2330b64bedc2`
- MockPool, Base Sepolia: `0x01b8ef233522d191826cfbe9951cba545915d67d` (seeded price 1000 mUSDC/mWETH)
- PriceGuardReactive (RSC), Lasna: `0xd82c8a64d3294b3f44c22da72757d91798dfbb3a` (funded 3 lREACT; SL 800 / TP 1200)
- StopLossGuard, Base Sepolia: `0x39cf24413b3e02e09d0d9b68c7b5a6e15c050044` (funded 0.008 ETH for callback fees)

## Funding trail (Sepolia)
- han-farm → project wallet 0.05 ETH: `0xd27b87945da423927c0934bcb8a4e79ac8a0776993ce6e9f32a378cc6a044567`
- han-farm → project wallet 0.01 ETH: `0x395b8c5e1a87383415548c6bccbe1b6f86211109d0875b4f47890db890221c15`
- lREACT faucet request (0.04 ETH → 4.2 lREACT): `0x351e92e69ca7f805eb8af9df262e94c2c19e737b399b5ca7bf79dae7c643d212`
- Bridge Sepolia → Base Sepolia (0.012 ETH): `0x5b3213ec5db1b760b5f3215948cd3dd48d7adf15830f98232f4771b36bd5c805`

## STOP-LOSS run
- Origin swap tx (Base Sepolia): 0xd24b4ac02df38c39f7ec3b154cb6518f127db504a8a01352dbebc73b5c623fec  block 63708042  ts 1795663477 (03:24:37 UTC)
- Reactive tx (Lasna):           0x4bf37a4e95b0811b458857d48ffd32326e6e202b65ebe89563e3a7960227c813  block 9266663  ts 1795663476 (03:24:36 UTC; −1s cross-chain clock skew)
- Callback tx (Base Sepolia):    0xef1b07a129c2ffa8bff5c23c6200408e9a5e1c3c0c696c44bff096e893d91127  block 63708048  ts 1795663478 (03:24:38 UTC)
- FULL LOOP LATENCY: 1 second (origin event -> executed sell; guard executions 0 -> 1, position sold in full)

## TAKE-PROFIT run
- Origin swap tx (Base Sepolia): 0x3083e60256131a07f931cff83dc2fcee97f6d7b3b0374136ec9ab15875f101be  block 63708304  ts 1795663529 (03:25:29 UTC)
- Reactive tx (Lasna):           0x1a995f43a02bcc88b468689126d1d8ef35c108a0919337c846575a6798ee30e9  block 9266712  ts 1795663529 (03:25:29 UTC; same second)
- Callback tx (Base Sepolia):    0xed27764f3d66694dea6979bcdc67919aeea883bd6b1c67048a55890722d0f2b0  block 63708312  ts 1795663531 (03:25:31 UTC)
- FULL LOOP LATENCY: 2 seconds (origin event -> executed sell; guard executions 1 -> 2, position sold in full)
