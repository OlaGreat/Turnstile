// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Deployers} from "../lib/v4-core/test/utils/Deployers.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/types/PoolId.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {LPFeeLibrary} from "v4-core/libraries/LPFeeLibrary.sol";
import {HookMiner} from "v4-periphery/test/shared/HookMiner.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {TurnstileHook} from "../src/TurnstileHook.sol";
import {AmAmmAuction} from "../src/AmAmmAuction.sol";

/// @notice setFee(): every branch (cap check, manager-only gate) as its own named test, both
/// happy and sad paths, plus the boundary values (0 and exactly maxFee).
contract FeeManagementTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;

    TurnstileHook hook;
    PoolId poolId;
    MockERC20 token0;

    uint48 constant K = 10;
    uint24 constant MAX_FEE = 100_000;
    uint256 constant COOLDOWN = 20;
    uint24 constant DEFAULT_FEE = 3000;

    address manager1 = makeAddr("manager1");
    address other = makeAddr("other");

    function setUp() public {
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();

        uint160 flags = uint160(
            Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG
        );
        bytes memory constructorArgs = abi.encode(manager, K, MAX_FEE, COOLDOWN, DEFAULT_FEE, uint16(0));
        (address hookAddress, bytes32 salt) =
            HookMiner.find(address(this), flags, type(TurnstileHook).creationCode, constructorArgs);

        hook = new TurnstileHook{salt: salt}(IPoolManager(address(manager)), K, MAX_FEE, COOLDOWN, DEFAULT_FEE, 0);
        assertEq(address(hook), hookAddress, "hook address/flags mismatch");

        (key, poolId) = initPoolAndAddLiquidity(
            currency0, currency1, IHooks(address(hook)), LPFeeLibrary.DYNAMIC_FEE_FLAG, SQRT_PRICE_1_1
        );

        token0 = MockERC20(Currency.unwrap(currency0));
        token0.mint(manager1, 1_000_000 ether);
        vm.prank(manager1);
        token0.approve(address(hook), type(uint256).max);
    }

    function _activateManager1() internal {
        vm.prank(manager1);
        hook.bid(key, 1000, 1000 * K, DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);
    }

    // --- cap check ---

    function test_setFee_revertsWhenNewFeeExceedsMax() public {
        _activateManager1();
        vm.prank(manager1);
        vm.expectRevert(AmAmmAuction.FeeTooHigh.selector);
        hook.setFee(key, MAX_FEE + 1);
    }

    function test_setFee_succeedsWhenNewFeeExactlyAtMax() public {
        _activateManager1();
        vm.prank(manager1);
        hook.setFee(key, MAX_FEE);
        (,,, uint24 fee) = hook.topBid(poolId);
        assertEq(fee, MAX_FEE);
    }

    function test_setFee_succeedsWithZeroFee() public {
        _activateManager1();
        vm.prank(manager1);
        hook.setFee(key, 0);
        (,,, uint24 fee) = hook.topBid(poolId);
        assertEq(fee, 0);
    }

    // --- manager-only gate ---

    function test_setFee_revertsWhenNoManagerActive() public {
        vm.prank(other);
        vm.expectRevert(AmAmmAuction.NotManager.selector);
        hook.setFee(key, 1000);
    }

    function test_setFee_revertsForPendingChallenger_notYetActive() public {
        // manager1's bid is pending, not yet active — they are not the manager yet
        vm.prank(manager1);
        hook.bid(key, 1000, 1000 * K, DEFAULT_FEE);

        vm.prank(manager1);
        vm.expectRevert(AmAmmAuction.NotManager.selector);
        hook.setFee(key, 1000);
    }

    function test_setFee_revertsForExpiredFormerManager() public {
        uint128 rent = 100 ether;
        vm.prank(manager1);
        hook.bid(key, rent, rent * K, DEFAULT_FEE); // exact minimum deposit, no runway buffer
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        vm.roll(block.number + K + 1); // deposit fully depleted, manager expires on next update
        hook.pokeAuction(key);

        vm.prank(manager1);
        vm.expectRevert(AmAmmAuction.NotManager.selector);
        hook.setFee(key, 1000);
    }

    // --- happy path ---

    function test_setFee_updatesStoredFee() public {
        _activateManager1();
        vm.prank(manager1);
        hook.setFee(key, 4242);
        (,,, uint24 fee) = hook.topBid(poolId);
        assertEq(fee, 4242);
    }

    function test_setFee_canBeCalledMultipleTimes_lastWriteWins() public {
        _activateManager1();
        vm.startPrank(manager1);
        hook.setFee(key, 1000);
        hook.setFee(key, 2000);
        hook.setFee(key, 3000);
        vm.stopPrank();

        (,,, uint24 fee) = hook.topBid(poolId);
        assertEq(fee, 3000);
    }

    function test_setFee_emitsFeeUpdatedEvent() public {
        _activateManager1();
        vm.expectEmit(true, false, false, true);
        emit AmAmmAuction.FeeUpdated(poolId, 7777);
        vm.prank(manager1);
        hook.setFee(key, 7777);
    }
}
