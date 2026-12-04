// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { ISystemContract } from "@reactive/src/interfaces/ISystemContract.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { AbstractReactive } from "@reactive/src/base/AbstractReactive.sol";

/// @title PriceGuardReactive — Reactive Smart Contract (Lasna testnet) for the Stop-Loss / Take-Profit Guard.
/// @notice Subscribes to `Swap` events of a price pool on Base Sepolia (origin). Every swap's
///         post-trade price is checked against the stop-loss / take-profit thresholds; on a breach
///         it requests a callback that makes StopLossGuard (Base Sepolia) sell the position.
///         One-shot per direction until re-armed by the owner, so a single breach = a single sell.
/// @dev Chain/time notes for "Every Second Counts": Lasna blocks are ~1s with instant finality;
///      Base Sepolia blocks are ~2s (the buildathon brief warns to reason in timestamps, not blocks).
contract PriceGuardReactive is AbstractReactive {
    uint8 public constant ACTION_STOP_LOSS = 1;
    uint8 public constant ACTION_TAKE_PROFIT = 2;
    uint64 private constant CALLBACK_GAS_LIMIT = 1_000_000;

    uint256 public immutable originChainId;
    address public immutable pool;
    uint256 public immutable swapTopic0;

    address public owner;
    address public guard; // StopLossGuard on the destination chain

    uint256 public stopLossX1e18;
    uint256 public takeProfitX1e18;
    bool public stopLossArmed;
    bool public takeProfitArmed;

    // --- Evidence / observability (read these to audit the loop) ---
    uint256 public reactions; // total Swap events processed
    uint256 public callbacksSent;
    uint256 public lastPriceX1e18;
    uint256 public lastOriginTxHash;
    uint256 public lastOriginBlock;
    uint256 public lastAction;

    event ThresholdsSet(uint256 stopLossX1e18, uint256 takeProfitX1e18);
    event GuardSet(address indexed guard);
    event BreachDetected(uint8 indexed action, uint256 priceX1e18, uint256 originTxHash);
    event Rearmed();

    constructor(uint256 originChainId_, address pool_, uint256 stopLossX1e18_, uint256 takeProfitX1e18_) payable {
        originChainId = originChainId_;
        pool = pool_;
        swapTopic0 = uint256(keccak256("Swap(address,bool,uint256,uint256,uint256)"));
        owner = msg.sender;
        stopLossX1e18 = stopLossX1e18_;
        takeProfitX1e18 = takeProfitX1e18_;
        stopLossArmed = true;
        takeProfitArmed = true;

        SYSTEM.subscribe(originChainId_, pool_, swapTopic0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
    }

    modifier onlyOwner() {
        require(msg.sender == owner, "PriceGuardReactive: only owner");
        _;
    }

    /// @notice Deployment order (per Reactive docs): reactive first, callback contract second,
    ///         then wire the recipient here.
    function setGuard(address guard_) external onlyOwner {
        guard = guard_;
        emit GuardSet(guard_);
    }

    function setThresholds(uint256 stopLossX1e18_, uint256 takeProfitX1e18_) external onlyOwner {
        require(stopLossX1e18_ < takeProfitX1e18_, "PriceGuardReactive: sl >= tp");
        stopLossX1e18 = stopLossX1e18_;
        takeProfitX1e18 = takeProfitX1e18_;
        emit ThresholdsSet(stopLossX1e18_, takeProfitX1e18_);
    }

    /// @notice Re-arm both triggers after an execution (e.g. for a fresh position / second demo run).
    function rearm() external onlyOwner {
        stopLossArmed = true;
        takeProfitArmed = true;
        emit Rearmed();
    }

    /// @notice Settles outstanding debt from this contract's own lREACT balance.
    function coverDebt() external {
        _coverDebt();
    }

    /// @inheritdoc IReactive
    function react(LogRecord memory log_) external onlySystem {
        if (log_.topic0 != swapTopic0) {
            return; // Not our event: fall through cheaply, never revert (reverts are still billed).
        }

        // Swap data layout: (bool aToB, uint256 amountIn, uint256 amountOut, uint256 priceAfterX1e18)
        (,,, uint256 priceAfter) = abi.decode(log_.data, (bool, uint256, uint256, uint256));

        reactions++;
        lastPriceX1e18 = priceAfter;
        lastOriginTxHash = log_.txHash;
        lastOriginBlock = log_.blockNumber;

        if (priceAfter <= stopLossX1e18 && stopLossArmed) {
            stopLossArmed = false;
            _breach(ACTION_STOP_LOSS, priceAfter, log_.txHash);
        } else if (priceAfter >= takeProfitX1e18 && takeProfitArmed) {
            takeProfitArmed = false;
            _breach(ACTION_TAKE_PROFIT, priceAfter, log_.txHash);
        }
    }

    function _breach(uint8 action_, uint256 priceX1e18_, uint256 originTxHash_) internal {
        require(guard != address(0), "PriceGuardReactive: guard unset");
        lastAction = action_;
        callbacksSent++;
        emit BreachDetected(action_, priceX1e18_, originTxHash_);

        // The first payload argument MUST be an address placeholder: the network overwrites its
        // first 160 bits with this contract's address so the destination can authenticate us.
        bytes memory payload =
            abi.encodeWithSignature("onPriceBreach(address,uint8,uint256)", address(0), action_, priceX1e18_);

        SYSTEM.requestCallbackV_1_0(
            ISystemContract.CallbackConfiguration_V_1_0({
                chainId: originChainId, // destination = Base Sepolia (same chain as the origin pool)
                recipient: guard,
                gasLimit: CALLBACK_GAS_LIMIT,
                payload: payload
            })
        );
    }
}
