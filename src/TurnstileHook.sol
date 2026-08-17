// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {BaseHook} from "./BaseHook.sol";
import {AmAmmAuction} from "./AmAmmAuction.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/types/PoolId.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {BalanceDelta} from "v4-core/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "v4-core/types/BeforeSwapDelta.sol";
import {LPFeeLibrary} from "v4-core/libraries/LPFeeLibrary.sol";
import {IUnlockCallback} from "v4-core/interfaces/callback/IUnlockCallback.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title TurnstileHook
/// @notice A Uniswap v4 hook wiring am-AMM's auction-managed fee mechanism (see AmAmmAuction.sol
/// for the mechanism and its rent-velocity throttle) into beforeSwap. Pools must be initialized
/// with the dynamic-fee flag; when there's no active manager, `defaultFee` applies.
contract TurnstileHook is BaseHook, AmAmmAuction, IUnlockCallback {
    using PoolIdLibrary for PoolKey;
    using SafeERC20 for IERC20;

    /// @notice fee applied when no manager is currently active for a pool
    uint24 public immutable defaultFee;

    constructor(IPoolManager _poolManager, uint48 _K, uint24 _maxFee, uint256 _cooldownWindow, uint24 _defaultFee)
        BaseHook(_poolManager)
        AmAmmAuction(_K, _maxFee, _cooldownWindow)
    {
        defaultFee = _defaultFee;
    }

    function getHookPermissions() public pure override returns (Hooks.Permissions memory) {
        return Hooks.Permissions({
            beforeInitialize: false,
            afterInitialize: false,
            beforeAddLiquidity: false,
            afterAddLiquidity: false,
            beforeRemoveLiquidity: false,
            afterRemoveLiquidity: false,
            beforeSwap: true,
            afterSwap: false,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: false,
            afterSwapReturnDelta: false,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
    }

    function _beforeSwap(address, PoolKey calldata key, IPoolManager.SwapParams calldata, bytes calldata)
        internal
        override
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        PoolId poolId = key.toId();
        // already inside the swap's unlock session — call the auction logic directly
        _updateAuction(key, poolId);

        Bid memory top = topBid[poolId];
        uint24 fee = top.manager != address(0) ? top.fee : defaultFee;
        uint24 feeWithOverride = fee | LPFeeLibrary.OVERRIDE_FEE_FLAG;

        return (this.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, feeWithOverride);
    }

    /// @dev Donates accrued rent to current in-range LPs, denominated in key.currency0. This
    /// contract already holds the tokens (collected as bid deposits), so the debt donate()
    /// creates is settled immediately within the same unlocked callback.
    function _donate(PoolKey memory key, uint256 amount) internal override {
        poolManager.donate(key, amount, 0, bytes(""));
        poolManager.sync(key.currency0);
        IERC20(Currency.unwrap(key.currency0)).safeTransfer(address(poolManager), amount);
        poolManager.settle();
    }

    /// @dev Opens a fresh unlock session for top-level calls (bid, setFee, deposit management,
    /// a standalone poke) that aren't already running inside one.
    function _unlock(bytes memory data) internal override returns (bytes memory) {
        return poolManager.unlock(data);
    }

    /// @notice PoolManager callback for sessions opened by `_unlock`. Dispatches to the actual
    /// auction logic in AmAmmAuction, which can now safely donate accrued rent.
    function unlockCallback(bytes calldata data) external onlyPoolManager returns (bytes memory) {
        return _onUnlock(data);
    }
}
