// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { MockERC20 } from "./MockERC20.sol";

/// @title MockPool — minimal constant-product pool (Base Sepolia) acting as the price source.
/// @notice MOCK price source: a real Uniswap-style pool on Base Sepolia would emit the same kind
///         of price-bearing event; this stand-in keeps the demo self-contained and reproducible.
///         The `Swap` event carries the post-swap price, which is what the reactive contract
///         on Lasna subscribes to. Price = reserveB / reserveA, scaled by 1e18 (quote per risk asset).
contract MockPool {
    MockERC20 public immutable tokenA; // risk asset
    MockERC20 public immutable tokenB; // quote asset

    uint256 public reserveA;
    uint256 public reserveB;

    address public immutable owner;

    /// @notice Emitted on every swap. `priceAfterX1e18` is the new price of A denominated in B (x1e18).
    ///         This is the event the PriceGuardReactive contract subscribes to on Lasna.
    event Swap(address indexed trader, bool aToB, uint256 amountIn, uint256 amountOut, uint256 priceAfterX1e18);
    event LiquiditySeeded(uint256 amountA, uint256 amountB, uint256 priceX1e18);

    constructor(address tokenA_, address tokenB_) {
        tokenA = MockERC20(tokenA_);
        tokenB = MockERC20(tokenB_);
        owner = msg.sender;
    }

    /// @notice Current price of tokenA in tokenB, scaled by 1e18.
    function getPriceX1e18() public view returns (uint256) {
        require(reserveA > 0, "MockPool: no liquidity");
        return (reserveB * 1e18) / reserveA;
    }

    /// @notice One-time liquidity seed from the owner (testnet mock tokens).
    function seedLiquidity(uint256 amountA_, uint256 amountB_) external {
        require(msg.sender == owner, "MockPool: only owner");
        require(reserveA == 0 && reserveB == 0, "MockPool: already seeded");
        require(tokenA.transferFrom(msg.sender, address(this), amountA_), "MockPool: transfer A");
        require(tokenB.transferFrom(msg.sender, address(this), amountB_), "MockPool: transfer B");
        reserveA = amountA_;
        reserveB = amountB_;
        emit LiquiditySeeded(amountA_, amountB_, getPriceX1e18());
    }

    /// @notice Swap risk asset A for quote asset B (constant product, zero fee — mock).
    function swapAForB(uint256 amountIn_) external returns (uint256 amountOut) {
        require(amountIn_ > 0, "MockPool: zero in");
        require(tokenA.transferFrom(msg.sender, address(this), amountIn_), "MockPool: transfer in");
        amountOut = (reserveB * amountIn_) / (reserveA + amountIn_);
        reserveA += amountIn_;
        reserveB -= amountOut;
        require(tokenB.transfer(msg.sender, amountOut), "MockPool: transfer out");
        emit Swap(msg.sender, true, amountIn_, amountOut, getPriceX1e18());
    }

    /// @notice Swap quote asset B for risk asset A (constant product, zero fee — mock).
    function swapBForA(uint256 amountIn_) external returns (uint256 amountOut) {
        require(amountIn_ > 0, "MockPool: zero in");
        require(tokenB.transferFrom(msg.sender, address(this), amountIn_), "MockPool: transfer in");
        amountOut = (reserveA * amountIn_) / (reserveB + amountIn_);
        reserveB += amountIn_;
        reserveA -= amountOut;
        require(tokenA.transfer(msg.sender, amountOut), "MockPool: transfer out");
        emit Swap(msg.sender, false, amountIn_, amountOut, getPriceX1e18());
    }
}
