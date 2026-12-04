// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { AbstractCallback } from "@reactive/src/base/AbstractCallback.sol";
import { MockERC20 } from "./MockERC20.sol";
import { MockPool } from "./MockPool.sol";

/// @title StopLossGuard — destination-chain (Base Sepolia) guard that executes the sell.
/// @notice Holds a position in the risk asset (tokenA). When the PriceGuardReactive contract on
///         Lasna detects a threshold breach, Reactive Network delivers a callback here through
///         the Base Sepolia callback proxy; this contract then sells the whole position into the
///         pool automatically — no user transaction, no keeper bot.
///         Action 1 = stop-loss, action 2 = take-profit (both exit to the quote asset).
contract StopLossGuard is AbstractCallback {
    uint8 public constant ACTION_STOP_LOSS = 1;
    uint8 public constant ACTION_TAKE_PROFIT = 2;

    MockPool public immutable pool;
    MockERC20 public immutable tokenA;
    MockERC20 public immutable tokenB;
    address public immutable owner;

    uint256 public executions;
    uint256 public lastAction;
    uint256 public lastPriceX1e18;
    uint256 public lastAmountOut;

    event PositionDeposited(address indexed from, uint256 amountA);
    event GuardExecuted(uint8 indexed action, uint256 priceX1e18, uint256 amountInA, uint256 amountOutB, uint256 timestamp);
    event GuardSkipped(uint8 indexed action, uint256 priceX1e18, string reason);
    event Withdrawn(address indexed token, address indexed to, uint256 amount);

    /// @param callbackProxy_  Base Sepolia callback proxy (0x476F44b11F5C942c58f4c8E3d0300E5710743585).
    /// @param callbackSender_ Address of the PriceGuardReactive contract on Lasna (authorized sender).
    constructor(IPayable callbackProxy_, address callbackSender_, address pool_, address tokenA_, address tokenB_)
        payable
        AbstractCallback(callbackProxy_, callbackSender_)
    {
        pool = MockPool(pool_);
        tokenA = MockERC20(tokenA_);
        tokenB = MockERC20(tokenB_);
        owner = msg.sender;
    }

    modifier onlyOwner() {
        require(msg.sender == owner, "StopLossGuard: only owner");
        _;
    }

    /// @notice Owner deposits the risk-asset position this guard protects.
    function depositPosition(uint256 amountA_) external onlyOwner {
        require(tokenA.transferFrom(msg.sender, address(this), amountA_), "StopLossGuard: transfer");
        emit PositionDeposited(msg.sender, amountA_);
    }

    /// @notice Callback entry point, invoked by Reactive Network via the callback proxy.
    /// @dev The first argument is overwritten by the network with the reactive contract's address;
    ///      both guards (onlyServiceProvider + onlyCallbackSender) are required for authenticity.
    ///      Callbacks are billed to THIS contract in Base Sepolia ETH — keep it funded.
    function onPriceBreach(address reactive_, uint8 action_, uint256 priceX1e18_)
        external
        onlyServiceProvider
        onlyCallbackSender(reactive_)
    {
        require(action_ == ACTION_STOP_LOSS || action_ == ACTION_TAKE_PROFIT, "StopLossGuard: bad action");

        uint256 balanceA = tokenA.balanceOf(address(this));
        if (balanceA == 0) {
            emit GuardSkipped(action_, priceX1e18_, "no position");
            return;
        }

        tokenA.approve(address(pool), balanceA);
        uint256 amountOut = pool.swapAForB(balanceA);

        executions++;
        lastAction = action_;
        lastPriceX1e18 = priceX1e18_;
        lastAmountOut = amountOut;
        emit GuardExecuted(action_, priceX1e18_, balanceA, amountOut, block.timestamp);
    }

    /// @notice Lets anyone settle this contract's callback debt from its own balance.
    function coverDebt() external {
        _coverDebt();
    }

    /// @notice Owner withdraws tokens (e.g. the quote asset after an execution).
    function withdraw(address token_, uint256 amount_) external onlyOwner {
        require(MockERC20(token_).transfer(msg.sender, amount_), "StopLossGuard: withdraw");
        emit Withdrawn(token_, msg.sender, amount_);
    }

    /// @notice Owner withdraws native ETH not needed for callback billing.
    function withdrawNative(uint256 amount_) external onlyOwner {
        (bool ok,) = payable(msg.sender).call{ value: amount_ }("");
        require(ok, "StopLossGuard: native withdraw");
    }
}
