// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {BaseHook} from "../../src/BaseHook.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";

/// @notice A BaseHook with zero permissions and no overrides at all. TurnstileHook overrides
/// _beforeSwap and _afterRemoveLiquidity, so BaseHook's own default (revert HookNotImplemented)
/// bodies for those two are otherwise unreachable through it. This harness exists purely to call
/// those two defaults directly, the same way AmAmmAuctionHarness exists to reach AmAmmAuction's
/// internals directly. Not used in the real deployment.
contract BareHook is BaseHook {
    constructor(IPoolManager _poolManager) BaseHook(_poolManager) {}

    function getHookPermissions() public pure override returns (Hooks.Permissions memory) {
        return Hooks.Permissions({
            beforeInitialize: false,
            afterInitialize: false,
            beforeAddLiquidity: false,
            afterAddLiquidity: false,
            beforeRemoveLiquidity: false,
            afterRemoveLiquidity: false,
            beforeSwap: false,
            afterSwap: false,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: false,
            afterSwapReturnDelta: false,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
    }
}
