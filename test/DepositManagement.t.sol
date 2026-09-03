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

/// @notice topUpDeposit() and withdrawExcessDeposit(): every branch as its own named test —
/// manager-only gates, the withdrawal floor, and the exact boundary of that floor.
contract DepositManagementTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;

    TurnstileHook hook;
    PoolId poolId;
    MockERC20 token0;

    uint48 constant K = 10;
    uint24 constant MAX_FEE = 100_000;
    uint256 constant COOLDOWN = 20;
    uint24 constant DEFAULT_FEE = 3000;
    uint128 constant RENT = 100 ether;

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

    // extra runway (5*K*RENT worth of buffer) on top of the bare minimum, so withdrawal tests
    // have real headroom to work with
    function _activateManager1WithExtraDeposit() internal returns (uint128 deposit) {
        deposit = RENT * uint128(K) * 5;
        vm.prank(manager1);
        hook.bid(key, RENT, deposit, DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);
    }

    // --- topUpDeposit: manager-only gate ---

    function test_topUp_revertsWhenNoManagerActive() public {
        vm.prank(other);
        vm.expectRevert(AmAmmAuction.NotManager.selector);
        hook.topUpDeposit(key, 100);
    }

    function test_topUp_revertsForNonManagerCaller() public {
        _activateManager1WithExtraDeposit();
        vm.prank(other);
        vm.expectRevert(AmAmmAuction.NotManager.selector);
        hook.topUpDeposit(key, 100);
    }

    // --- topUpDeposit: happy path ---

    function test_topUp_increasesStoredDeposit() public {
        uint128 initialDeposit = _activateManager1WithExtraDeposit();
        vm.prank(manager1);
        hook.topUpDeposit(key, 500 ether);

        (,, uint128 deposit,) = hook.topBid(poolId);
        assertEq(deposit, initialDeposit + 500 ether);
    }

    function test_topUp_pullsTokensFromManager() public {
        _activateManager1WithExtraDeposit();
        uint256 balBefore = token0.balanceOf(manager1);
        uint256 hookBalBefore = token0.balanceOf(address(hook));

        vm.prank(manager1);
        hook.topUpDeposit(key, 500 ether);

        assertEq(balBefore - token0.balanceOf(manager1), 500 ether, "manager should be debited");
        assertEq(token0.balanceOf(address(hook)) - hookBalBefore, 500 ether, "hook should receive the top-up");
    }

    function test_topUp_withZeroAmount_isANoOp() public {
        uint128 initialDeposit = _activateManager1WithExtraDeposit();
        vm.prank(manager1);
        hook.topUpDeposit(key, 0);

        (,, uint128 deposit,) = hook.topBid(poolId);
        assertEq(deposit, initialDeposit);
    }

    function test_topUp_canBeCalledRepeatedly_accumulates() public {
        uint128 initialDeposit = _activateManager1WithExtraDeposit();
        vm.startPrank(manager1);
        hook.topUpDeposit(key, 100 ether);
        hook.topUpDeposit(key, 200 ether);
        hook.topUpDeposit(key, 300 ether);
        vm.stopPrank();

        (,, uint128 deposit,) = hook.topBid(poolId);
        assertEq(deposit, initialDeposit + 600 ether);
    }

    // --- withdrawExcessDeposit: manager-only gate ---

    function test_withdraw_revertsWhenNoManagerActive() public {
        vm.prank(other);
        vm.expectRevert(AmAmmAuction.NotManager.selector);
        hook.withdrawExcessDeposit(key, 100);
    }

    function test_withdraw_revertsForNonManagerCaller() public {
        _activateManager1WithExtraDeposit();
        vm.prank(other);
        vm.expectRevert(AmAmmAuction.NotManager.selector);
        hook.withdrawExcessDeposit(key, 100);
    }

    // --- withdrawExcessDeposit: the K-block floor, at its exact boundary ---

    function test_withdraw_revertsWhenResultWouldDropBelowKBlockFloor() public {
        uint128 deposit = _activateManager1WithExtraDeposit();
        uint128 minDeposit = RENT * uint128(K);
        uint128 excess = deposit - minDeposit;

        vm.prank(manager1);
        vm.expectRevert(AmAmmAuction.WithdrawalBelowMinDeposit.selector);
        hook.withdrawExcessDeposit(key, excess + 1); // one wei past the floor
    }

    function test_withdraw_succeedsWhenLandingExactlyOnKBlockFloor() public {
        uint128 deposit = _activateManager1WithExtraDeposit();
        uint128 minDeposit = RENT * uint128(K);
        uint128 excess = deposit - minDeposit;

        vm.prank(manager1);
        hook.withdrawExcessDeposit(key, excess); // lands exactly on the floor, should succeed

        (,, uint128 depositAfter,) = hook.topBid(poolId);
        assertEq(depositAfter, minDeposit);
    }

    function test_withdraw_revertsForAnyAmountOnceAlreadyAtFloor() public {
        uint128 deposit = _activateManager1WithExtraDeposit();
        uint128 minDeposit = RENT * uint128(K);
        uint128 excess = deposit - minDeposit;

        vm.startPrank(manager1);
        hook.withdrawExcessDeposit(key, excess); // now sitting exactly at the floor

        vm.expectRevert(AmAmmAuction.WithdrawalBelowMinDeposit.selector);
        hook.withdrawExcessDeposit(key, 1); // even 1 wei more should revert
        vm.stopPrank();
    }

    // --- withdrawExcessDeposit: happy path ---

    function test_withdraw_transfersTokensBackToManager() public {
        _activateManager1WithExtraDeposit();
        uint256 balBefore = token0.balanceOf(manager1);

        vm.prank(manager1);
        hook.withdrawExcessDeposit(key, 200 ether);

        assertEq(token0.balanceOf(manager1) - balBefore, 200 ether);
    }

    function test_withdraw_partialThenPartial_bothSucceedWithinFloor() public {
        uint128 deposit = _activateManager1WithExtraDeposit();
        uint128 minDeposit = RENT * uint128(K);
        uint128 excess = deposit - minDeposit;
        uint128 firstWithdrawal = excess / 2;

        vm.startPrank(manager1);
        hook.withdrawExcessDeposit(key, firstWithdrawal);
        hook.withdrawExcessDeposit(key, excess - firstWithdrawal);
        vm.stopPrank();

        (,, uint128 depositAfter,) = hook.topBid(poolId);
        assertEq(depositAfter, minDeposit);
    }

    function test_withdraw_withZeroAmount_isANoOp() public {
        uint128 deposit = _activateManager1WithExtraDeposit();
        vm.prank(manager1);
        hook.withdrawExcessDeposit(key, 0);

        (,, uint128 depositAfter,) = hook.topBid(poolId);
        assertEq(depositAfter, deposit);
    }
}
