// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {BaseHook} from "./BaseHook.sol";
import {AmAmmAuction} from "./AmAmmAuction.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/types/PoolId.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {BalanceDelta, BalanceDeltaLibrary, toBalanceDelta} from "v4-core/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "v4-core/types/BeforeSwapDelta.sol";
import {LPFeeLibrary} from "v4-core/libraries/LPFeeLibrary.sol";
import {IUnlockCallback} from "v4-core/interfaces/callback/IUnlockCallback.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title TurnstileHook
/// @notice A Uniswap v4 hook wiring am-AMM's auction-managed fee mechanism (see AmAmmAuction.sol
/// for the mechanism and its rent-velocity throttle) into beforeSwap. Pools must be initialized
/// with the dynamic-fee flag; when there's no active manager, `defaultFee` applies.
///
/// Also implements withdrawal-fee protection (am-AMM paper, Appendix B): while a manager is
/// active, LPs pay a small fee to the manager on removal, so they can't strategically withdraw
/// the instant they see volatility land but before the manager has a chance to arbitrage the
/// pool back to true price. The paper derives a specific rate, `1 - 2*sqrt(fcap)/(1+fcap)`, but
/// our own derivation of that formula does not reproduce the paper's own worked example (it
/// gives ~80% for a 1% fee cap, not the ~0.0001% / $12.38-on-$1M their text states) — given the
/// PDF-extraction issues we've already hit reading this paper, we don't trust our reconstruction
/// of that constant enough to hardcode it into a fee that moves real funds. So `withdrawalFeeBps`
/// is an explicit, configurable parameter instead: same protective mechanism the paper describes,
/// without importing a formula we can't independently verify.
contract TurnstileHook is BaseHook, AmAmmAuction, IUnlockCallback {
    using PoolIdLibrary for PoolKey;
    using SafeERC20 for IERC20;
    using BalanceDeltaLibrary for BalanceDelta;

    /// @notice fee applied when no manager is currently active for a pool
    uint24 public immutable defaultFee;
    /// @notice fee, in bps, an LP pays to the active manager on liquidity removal
    uint16 public immutable withdrawalFeeBps;

    constructor(
        IPoolManager _poolManager,
        uint48 _K,
        uint24 _maxFee,
        uint256 _cooldownWindow,
        uint24 _defaultFee,
        uint16 _withdrawalFeeBps
    ) BaseHook(_poolManager) AmAmmAuction(_K, _maxFee, _cooldownWindow) {
        defaultFee = _defaultFee;
        withdrawalFeeBps = _withdrawalFeeBps;
    }

    function getHookPermissions() public pure override returns (Hooks.Permissions memory) {
        return Hooks.Permissions({
            beforeInitialize: false,
            afterInitialize: false,
            beforeAddLiquidity: false,
            afterAddLiquidity: false,
            beforeRemoveLiquidity: false,
            afterRemoveLiquidity: true,
            beforeSwap: true,
            afterSwap: false,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: false,
            afterSwapReturnDelta: false,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: true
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

    /// @dev Charges the withdrawal fee to the current manager, if one is active. `delta`'s
    /// components are the LP's principal + fees owed (positive, per IHooks) — we take a bps cut
    /// of each and return it as a positive BalanceDelta, which reduces what the LP actually
    /// receives by that amount. No manager, no fee: there's no one this protects.
    function _afterRemoveLiquidity(
        address,
        PoolKey calldata key,
        IPoolManager.ModifyLiquidityParams calldata,
        BalanceDelta delta,
        BalanceDelta,
        bytes calldata
    ) internal override returns (bytes4, BalanceDelta) {
        address currentManager = topBid[key.toId()].manager;
        if (currentManager == address(0) || withdrawalFeeBps == 0) {
            return (this.afterRemoveLiquidity.selector, BalanceDelta.wrap(0));
        }

        uint128 amount0 = uint128(delta.amount0() < 0 ? int128(0) : delta.amount0());
        uint128 amount1 = uint128(delta.amount1() < 0 ? int128(0) : delta.amount1());

        uint128 fee0 = amount0 * withdrawalFeeBps / 10_000;
        uint128 fee1 = amount1 * withdrawalFeeBps / 10_000;

        if (fee0 > 0) poolManager.take(key.currency0, currentManager, fee0);
        if (fee1 > 0) poolManager.take(key.currency1, currentManager, fee1);

        return (this.afterRemoveLiquidity.selector, toBalanceDelta(int128(fee0), int128(fee1)));
    }

    error SettlementMismatch(uint256 expected, uint256 actual);
    error DonateDeltaMismatch(int128 expected, int128 actual);

    /// @dev Donates accrued rent to current in-range LPs, denominated in key.currency0. This
    /// contract already holds the tokens (collected as bid deposits), so the debt donate()
    /// creates is settled immediately within the same unlocked callback. Both returned values
    /// are checked against what we asked for rather than ignored: `donate`'s delta should
    /// mirror the amount we passed in exactly, and `settle`'s `paid` catches a fee-on-transfer
    /// currency0 silently underpaying — either mismatch means an assumption about currency0's
    /// behavior no longer holds, and that should surface immediately, not as accounting drift.
    function _donate(PoolKey memory key, uint256 amount) internal override {
        BalanceDelta delta = poolManager.donate(key, amount, 0, bytes(""));
        int128 expectedDelta = -int128(int256(amount));
        if (delta.amount0() != expectedDelta) revert DonateDeltaMismatch(expectedDelta, delta.amount0());

        poolManager.sync(key.currency0);
        IERC20(Currency.unwrap(key.currency0)).safeTransfer(address(poolManager), amount);
        uint256 paid = poolManager.settle();
        if (paid != amount) revert SettlementMismatch(amount, paid);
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
