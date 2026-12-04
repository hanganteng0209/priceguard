#!/usr/bin/env bash
# Reactive Stop-Loss / Take-Profit Guard — deployment & demo runbook.
# Usage: ./deploy.sh <phase>
#   fund        Sepolia ETH -> lREACT (faucet contract) + bridge ETH to Base Sepolia
#   base        deploy mock tokens + pool on Base Sepolia, seed liquidity (price = 1000)
#   reactive    deploy PriceGuardReactive on Lasna (funded with lREACT)
#   guard       deploy StopLossGuard on Base Sepolia, wire setGuard, deposit 10 mWETH position
#   trigger-sl  crash the price with a 30 mWETH swap -> stop-loss must fire; collect evidence
#   trigger-tp  rearm + new position + pump with 80,000 mUSDC swap -> take-profit must fire
#   evidence    print the evidence summary (addresses, tx hashes, timestamps, latencies)
#
# Prereq: wallet funded with >= 0.055 Sepolia ETH (see BUILD-LOG.md / README "Funding").
# State is kept in deploy-state.env so phases can run in separate sessions.
set -uo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.foundry/bin:$PATH"
set -a; [ -f .env ] && . ./.env; [ -f deploy-state.env ] && . ./deploy-state.env; set +a

SEPOLIA_RPC="https://ethereum-sepolia-rpc.publicnode.com"
BASE_RPC="https://sepolia.base.org"
LASNA_RPC="https://lasna-rpc.rnk.dev/"
FAUCET="0x9b9BB25f1A81078C544C829c5EB7822d747Cf434"          # lREACT faucet (Ethereum Sepolia)
BRIDGE="0xfd0Bf71F60660E2f608ed56e1659C450eB113120"          # L1StandardBridge for Base Sepolia (v2.8.0, verified)
CALLBACK_PROXY_BASE="0x476F44b11F5C942c58f4c8E3d0300E5710743585"
BASE_CHAIN_ID=84532
SL_X1E18="800000000000000000000"      # stop-loss: 800 mUSDC per mWETH
TP_X1E18="1200000000000000000000"     # take-profit: 1200
E18="000000000000000000"

save_state() { grep -E '^[A-Z_]+=' deploy-state.env 2>/dev/null | sort -u > /tmp/st.txt || true; }
set_state() { touch deploy-state.env; grep -v "^$1=" deploy-state.env > /tmp/st.txt || true; echo "$1=$2" >> /tmp/st.txt; mv /tmp/st.txt deploy-state.env; export "$1=$2"; }
bal() { cast balance "$WALLET_ADDRESS" --rpc-url "$1" 2>/dev/null || echo 0; }
wait_bal() { # $1 rpc, $2 min wei, $3 label
  for i in $(seq 1 40); do b=$(bal "$1"); if python3 -c "import sys; sys.exit(0 if $b >= $2 else 1)" 2>/dev/null; then echo "OK $3 balance=$b"; return 0; fi; sleep 15; done
  echo "TIMEOUT waiting for $3 (last=$b)"; return 1; }

phase_fund() {
  echo "Sepolia ETH: $(bal $SEPOLIA_RPC)"
  echo ">> lREACT faucet: request(address) with 0.04 ETH -> expect 4 lREACT"
  cast send "$FAUCET" "request(address)" "$WALLET_ADDRESS" --value 0.04ether \
    --rpc-url "$SEPOLIA_RPC" --private-key "$PRIVATE_KEY" || return 1
  wait_bal "$LASNA_RPC" "3000000000000000000" "Lasna lREACT >= 3" || return 1
  echo ">> Bridge 0.012 ETH Sepolia -> Base Sepolia via L1StandardBridge.depositETH"
  cast send "$BRIDGE" "depositETH(uint32,bytes)" 200000 0x --value 0.012ether \
    --rpc-url "$SEPOLIA_RPC" --private-key "$PRIVATE_KEY" || return 1
  wait_bal "$BASE_RPC" "8000000000000000" "Base Sepolia ETH >= 0.008" || return 1
}

deploy_addr() { python3 -c "import json,sys; print(json.load(sys.stdin)['deployedTo'])"; }

# forge create (v1.10) miscounts constructor args on this setup; deploy via cast instead.
create_contract() { # $1 artifact, $2 ctor sig, $3 rpc, $4 value("" if none), rest: ctor args
  local artifact="$1" sig="$2" rpc="$3" value="$4"; shift 4
  local bc enc out
  bc=$(forge inspect "$artifact" bytecode) || return 1
  enc=$(cast abi-encode "$sig" "$@") || return 1
  if [ -n "$value" ]; then
    out=$(cast send --rpc-url "$rpc" --private-key "$PRIVATE_KEY" --json --value "$value" --create "${bc}${enc#0x}") || return 1
  else
    out=$(cast send --rpc-url "$rpc" --private-key "$PRIVATE_KEY" --json --create "${bc}${enc#0x}") || return 1
  fi
  echo "$out" | python3 -c "import json,sys; print(json.load(sys.stdin)['contractAddress'])"
}

phase_base() {
  A=$(create_contract src/MockERC20.sol:MockERC20 "constructor(string,string)" "$BASE_RPC" "" "MockWrappedEther" "mWETH")
  B=$(create_contract src/MockERC20.sol:MockERC20 "constructor(string,string)" "$BASE_RPC" "" "MockUSDCoin" "mUSDC")
  POOL=$(create_contract src/MockPool.sol:MockPool "constructor(address,address)" "$BASE_RPC" "" "$A" "$B")
  set_state TOKEN_A "$A"; set_state TOKEN_B "$B"; set_state POOL "$POOL"
  echo "TOKEN_A=$A TOKEN_B=$B POOL=$POOL"
  cast send "$A" "mint(address,uint256)" "$WALLET_ADDRESS" "1000000$E18" --rpc-url "$BASE_RPC" --private-key "$PRIVATE_KEY" >/dev/null
  cast send "$B" "mint(address,uint256)" "$WALLET_ADDRESS" "1000000$E18" --rpc-url "$BASE_RPC" --private-key "$PRIVATE_KEY" >/dev/null
  cast send "$A" "approve(address,uint256)" "$POOL" "100$E18" --rpc-url "$BASE_RPC" --private-key "$PRIVATE_KEY" >/dev/null
  cast send "$B" "approve(address,uint256)" "$POOL" "100000$E18" --rpc-url "$BASE_RPC" --private-key "$PRIVATE_KEY" >/dev/null
  cast send "$POOL" "seedLiquidity(uint256,uint256)" "100$E18" "100000$E18" --rpc-url "$BASE_RPC" --private-key "$PRIVATE_KEY"
  echo "Pool price (expect 1000e18): $(cast call "$POOL" 'getPriceX1e18()(uint256)' --rpc-url "$BASE_RPC")"
}

phase_reactive() {
  RSC=$(create_contract src/PriceGuardReactive.sol:PriceGuardReactive "constructor(uint256,address,uint256,uint256)" "$LASNA_RPC" "3ether" "$BASE_CHAIN_ID" "$POOL" "$SL_X1E18" "$TP_X1E18")
  set_state RSC "$RSC"
  echo "RSC (Lasna) = $RSC  — subscription to pool Swap events is live from the constructor."
}

phase_guard() {
  GUARD=$(create_contract src/StopLossGuard.sol:StopLossGuard "constructor(address,address,address,address,address)" "$BASE_RPC" "0.008ether" "$CALLBACK_PROXY_BASE" "$RSC" "$POOL" "$TOKEN_A" "$TOKEN_B")
  set_state GUARD "$GUARD"
  echo "GUARD (Base Sepolia) = $GUARD"
  cast send "$RSC" "setGuard(address)" "$GUARD" --rpc-url "$LASNA_RPC" --private-key "$PRIVATE_KEY" >/dev/null
  cast send "$TOKEN_A" "approve(address,uint256)" "$GUARD" "10$E18" --rpc-url "$BASE_RPC" --private-key "$PRIVATE_KEY" >/dev/null
  cast send "$GUARD" "depositPosition(uint256)" "10$E18" --rpc-url "$BASE_RPC" --private-key "$PRIVATE_KEY"
  echo "Position deposited: 10 mWETH under guard protection."
}

collect_evidence() { # $1 = label (SL/TP), $2 = origin tx hash, $3 = executions before
  local label="$1" otx="$2" before="$3"
  local oblock ots cblock cts rblock rts
  oblock=$(cast tx "$otx" --rpc-url "$BASE_RPC" --json | python3 -c "import json,sys; print(int(json.load(sys.stdin)['blockNumber'],16))")
  ots=$(cast block "$oblock" --rpc-url "$BASE_RPC" --json | python3 -c "import json,sys; print(int(json.load(sys.stdin)['timestamp'],16))")
  for i in $(seq 1 30); do
    now=$(cast call "$GUARD" 'executions()(uint256)' --rpc-url "$BASE_RPC")
    [ "$now" -gt "$before" ] && break; sleep 10
  done
  echo "executions: $before -> $now"
  # Callback tx = the tx carrying GuardExecuted on Base Sepolia, from the origin block onward
  ctx=$(cast logs --rpc-url "$BASE_RPC" --address "$GUARD" --from-block "$oblock" \
        "GuardExecuted(uint8,uint256,uint256,uint256,uint256)" --json | python3 -c "import json,sys; d=json.load(sys.stdin); print(d[0]['transactionHash'])")
  cblock=$(cast tx "$ctx" --rpc-url "$BASE_RPC" --json | python3 -c "import json,sys; print(int(json.load(sys.stdin)['blockNumber'],16))")
  cts=$(cast block "$cblock" --rpc-url "$BASE_RPC" --json | python3 -c "import json,sys; print(int(json.load(sys.stdin)['timestamp'],16))")
  # Reactive tx on Lasna = the tx carrying BreachDetected
  lblock=$(cast block-number --rpc-url "$LASNA_RPC")
  rtx=$(cast logs --rpc-url "$LASNA_RPC" --address "$RSC" --from-block $((lblock-2000)) \
        "BreachDetected(uint8,uint256,uint256)" --json | python3 -c "import json,sys; d=json.load(sys.stdin); print(d[-1]['transactionHash'])")
  rblock=$(cast tx "$rtx" --rpc-url "$LASNA_RPC" --json | python3 -c "import json,sys; print(int(json.load(sys.stdin)['blockNumber'],16))")
  rts=$(cast block "$rblock" --rpc-url "$LASNA_RPC" --json | python3 -c "import json,sys; print(int(json.load(sys.stdin)['timestamp'],16))")
  {
    echo "## $label run"
    echo "- Origin swap tx (Base Sepolia): $otx  block $oblock  ts $ots"
    echo "- Reactive tx (Lasna):           $rtx  block $rblock  ts $rts  (+$((rts-ots))s after origin)"
    echo "- Callback tx (Base Sepolia):    $ctx  block $cblock  ts $cts"
    echo "- FULL LOOP LATENCY: $((cts-ots)) seconds (origin event -> executed sell)"
  } | tee -a ../evidence/evidence.md
}

phase_trigger_sl() {
  before=$(cast call "$GUARD" 'executions()(uint256)' --rpc-url "$BASE_RPC")
  cast send "$TOKEN_A" "approve(address,uint256)" "$POOL" "30$E18" --rpc-url "$BASE_RPC" --private-key "$PRIVATE_KEY" >/dev/null
  otx=$(cast send "$POOL" "swapAForB(uint256)" "30$E18" --rpc-url "$BASE_RPC" --private-key "$PRIVATE_KEY" --json | python3 -c "import json,sys; print(json.load(sys.stdin)['transactionHash'])")
  echo "Origin swap tx: $otx ; price now: $(cast call "$POOL" 'getPriceX1e18()(uint256)' --rpc-url "$BASE_RPC")"
  collect_evidence "STOP-LOSS" "$otx" "$before"
}

phase_trigger_tp() {
  cast send "$RSC" "rearm()" --rpc-url "$LASNA_RPC" --private-key "$PRIVATE_KEY" >/dev/null
  cast send "$TOKEN_A" "approve(address,uint256)" "$GUARD" "10$E18" --rpc-url "$BASE_RPC" --private-key "$PRIVATE_KEY" >/dev/null
  cast send "$GUARD" "depositPosition(uint256)" "10$E18" --rpc-url "$BASE_RPC" --private-key "$PRIVATE_KEY" >/dev/null
  before=$(cast call "$GUARD" 'executions()(uint256)' --rpc-url "$BASE_RPC")
  cast send "$TOKEN_B" "approve(address,uint256)" "$POOL" "80000$E18" --rpc-url "$BASE_RPC" --private-key "$PRIVATE_KEY" >/dev/null
  otx=$(cast send "$POOL" "swapBForA(uint256)" "80000$E18" --rpc-url "$BASE_RPC" --private-key "$PRIVATE_KEY" --json | python3 -c "import json,sys; print(json.load(sys.stdin)['transactionHash'])")
  echo "Origin swap tx: $otx ; price now: $(cast call "$POOL" 'getPriceX1e18()(uint256)' --rpc-url "$BASE_RPC")"
  collect_evidence "TAKE-PROFIT" "$otx" "$before"
}

phase_evidence() { cat ../evidence/evidence.md 2>/dev/null; echo; cat deploy-state.env; }

case "${1:-}" in
  fund) phase_fund ;; base) phase_base ;; reactive) phase_reactive ;; guard) phase_guard ;;
  trigger-sl) phase_trigger_sl ;; trigger-tp) phase_trigger_tp ;; evidence) phase_evidence ;;
  *) echo "usage: $0 fund|base|reactive|guard|trigger-sl|trigger-tp|evidence" ;;
esac
