// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import {Test} from "forge-std/Test.sol";
import {Deployers} from "@uniswap/v4-core/test/utils/Deployers.sol";
import {PoolSwapTest} from "v4-core/test/PoolSwapTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";

import {PoolId, PoolIdLibrary} from "v4-core/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "v4-core/types/Currency.sol";
import {StateLibrary} from "v4-core/libraries/StateLibrary.sol";
import {SwapParams, ModifyLiquidityParams} from "v4-core/types/PoolOperation.sol";

import {Hooks} from "v4-core/libraries/Hooks.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";

import {TakeProfitsHook} from "../src/TakeProfitsHook.sol";

contract TakeProfitsHookTest is Test, Deployers {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for bytes32;
    using CurrencyLibrary for Currency;

    Currency token0;
    Currency token1;

    TakeProfitsHook hook;

    function setUp() public {
        deployFreshManagerAndRouters();

        (token0, token1) = deployMintAndApprove2Currencies();

        uint160 flags = uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.AFTER_SWAP_FLAG);
        address hookAddress = address(flags);
        deployCodeTo("TakeProfitsHook.sol", abi.encode(manager, ""), hookAddress);
        hook = TakeProfitsHook(hookAddress);

        MockERC20(Currency.unwrap(token0)).approve(address(hook), type(uint256).max);
        MockERC20(Currency.unwrap(token1)).approve(address(hook), type(uint256).max);

        (key, ) = initPool(token0, token1, hook, 3000, SQRT_PRICE_1_1);

        modifyLiquidityRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams({
                tickLower: -60,
                tickUpper: 60,
                liquidityDelta: 10 ether,
                salt: bytes32(0)
            }),
            ZERO_BYTES
        );
        modifyLiquidityRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams({
                tickLower: -120,
                tickUpper: 120,
                liquidityDelta: 10 ether,
                salt: bytes32(0)
            }),
            ZERO_BYTES
        );
        modifyLiquidityRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams({
                tickLower: TickMath.minUsableTick(60),
                tickUpper: TickMath.maxUsableTick(60),
                liquidityDelta: 10 ether,
                salt: bytes32(0)
            }),
            ZERO_BYTES
        );
    }

    function onERC1155Received(address, address, uint256, uint256, bytes calldata) external pure returns (bytes4) {
        return this.onERC1155Received.selector;
    }
    
    function onERC1155BatchReceived(address, address, uint256[] calldata, uint256[] calldata, bytes calldata)
        external
        pure
        returns (bytes4)
    {
        return this.onERC1155BatchReceived.selector;
    }

    function test_placeOrder() public {
        int24 tick = 100;
        uint256 amount = 10e18;
        bool zeroForOne = true;

        uint256 originalBalance = token0.balanceOfSelf();

        int24 tickLower = hook.placeOrder(key, tick, zeroForOne, amount);

        uint256 newBalance = token0.balanceOfSelf();

        assertEq(tickLower, 60);
        assertEq(originalBalance - newBalance, amount);

        uint256 positionId = hook.getPositionId(key, tickLower, zeroForOne);
        uint256 tokenBalance = hook.balanceOf(address(this), positionId);
        assertTrue(positionId != 0);
        assertEq(tokenBalance, amount);
    }

    function test_cancelOrder() public {
        int24 tick = 100;
        uint256 amount = 10e18;
        bool zeroForOne = true;

        uint256 originalBalance = token0.balanceOfSelf();
        int24 tickLower = hook.placeOrder(key, tick, zeroForOne, amount);
        uint256 newBalance = token0.balanceOfSelf();

        assertEq(tickLower, 60);
        assertEq(originalBalance - newBalance, amount);

        uint256 positionId = hook.getPositionId(key, tickLower, zeroForOne);
        uint256 tokenBalance = hook.balanceOf(address(this), positionId);
        assertEq(tokenBalance, amount);

        hook.cancelOrder(key, tick, zeroForOne);

        uint256 finalBalance = token0.balanceOfSelf();
        assertEq(finalBalance, originalBalance);
        assertEq(hook.balanceOf(address(this), positionId), 0);
    }

    function test_orderExecute_zeroForOne() public {
        int24 tick = 100;
        uint256 amount = 1 ether;
        bool zeroForOne = true;

        int24 tickLower = hook.placeOrder(key, tick, zeroForOne, amount);

        SwapParams memory params = SwapParams({
            zeroForOne: !zeroForOne,
            amountSpecified: -1 ether,
            sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1
        });
        PoolSwapTest.TestSettings memory ts = PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});
        swapRouter.swap(key, params, ts, ZERO_BYTES);

        uint256 pending = hook.pendingOrders(key.toId(), tickLower, zeroForOne);
        assertEq(pending, 0);

        uint256 positionId = hook.getPositionId(key, tickLower, zeroForOne);
        uint256 claimable = hook.claimableOutputTokens(positionId);
        assertGt(claimable, 0);

        uint256 before = token1.balanceOfSelf();
        hook.redeem(key, tick, zeroForOne, amount);
        uint256 after_ = token1.balanceOfSelf();
        assertEq(after_ - before, claimable);
    }

    function test_orderExecute_oneForZero() public {
        int24 tick = -100;
        uint256 amount = 10 ether;
        bool zeroForOne = false;

        int24 tickLower = hook.placeOrder(key, tick, zeroForOne, amount);

        SwapParams memory params = SwapParams({
            zeroForOne: true,
            amountSpecified: -1 ether,
            sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1
        });
        PoolSwapTest.TestSettings memory ts = PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});
        swapRouter.swap(key, params, ts, ZERO_BYTES);

        uint256 pending = hook.pendingOrders(key.toId(), tickLower, zeroForOne);
        assertEq(pending, 0);

        uint256 positionId = hook.getPositionId(key, tickLower, zeroForOne);
        uint256 claimable = hook.claimableOutputTokens(positionId);
        assertGt(claimable, 0);

        uint256 b0 = token0.balanceOfSelf();
        hook.redeem(key, tick, zeroForOne, amount);
        uint256 b1 = token0.balanceOfSelf();
        assertEq(b1 - b0, claimable);
    }

    function test_multiple_orderExecute_zeroForOne_onlyOne() public {
        PoolSwapTest.TestSettings memory ts =
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});

        uint256 amount = 0.01 ether;
        int24 t0 = hook.placeOrder(key, 0,  true, amount);
        int24 t1 = hook.placeOrder(key, 60, true, amount);
        assertEq(t0, 0);
        assertEq(t1, 60);

        (, int24 currentTick,,) = manager.getSlot0(key.toId());
        assertEq(currentTick, 0);

        SwapParams memory params = SwapParams({
            zeroForOne: false,
            amountSpecified: -0.1 ether,
            sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1
        });
        swapRouter.swap(key, params, ts, ZERO_BYTES);

        assertEq(hook.pendingOrders(key.toId(), 0, true), 0);
        assertEq(hook.pendingOrders(key.toId(), 60, true), amount);
    }

    function test_multiple_orderExecute_zeroForOne_both() public {
        PoolSwapTest.TestSettings memory ts =
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});

        uint256 amount = 0.01 ether;
        int24 t0 = hook.placeOrder(key, 0,  true, amount);
        int24 t1 = hook.placeOrder(key, 60, true, amount);
        assertEq(t0, 0);
        assertEq(t1, 60);

        SwapParams memory params = SwapParams({
            zeroForOne: false,
            amountSpecified: -0.5 ether,
            sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1
        });
        swapRouter.swap(key, params, ts, ZERO_BYTES);

        assertEq(hook.pendingOrders(key.toId(), 0,  true), 0);
        assertEq(hook.pendingOrders(key.toId(), 60, true), 0);
    }
}
