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

/// @notice Granular lifecycle/boundary tests for `_updateAuction` beyond the core scenarios in
/// TurnstileHook.t.sol: exact block boundaries for activation and expiry, same-block idempotency,
/// permissionless poking, and the outgoing-manager refund path (distinct from refunding an
/// outbid *pending challenger*, which TurnstileHook.t.sol already covers).
contract AuctionLifecycleTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;

    TurnstileHook hook;
    PoolId poolId;
    MockERC20 token0;

    uint48 constant K = 10;
    uint24 constant MAX_FEE = 100_000;
    uint256 constant COOLDOWN = 20;
    uint24 constant DEFAULT_FEE = 3000;

    address manager1 = makeAddr("manager1");
    address manager2 = makeAddr("manager2");
    address stranger = makeAddr("stranger");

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
        address[2] memory bidders = [manager1, manager2];
        for (uint256 i = 0; i < 2; i++) {
            token0.mint(bidders[i], 1_000_000 ether);
            vm.prank(bidders[i]);
            token0.approve(address(hook), type(uint256).max);
        }
    }

    function _bidWithExtraDeposit(address bidder, uint128 rent) internal {
        vm.prank(bidder);
        hook.bid(key, rent, rent * uint128(K) * 10, DEFAULT_FEE); // 10x runway, avoids incidental expiry
    }

    // --- activation: exact K-block boundary ---

    function test_activation_stillPending_oneBlockBeforeK() public {
        _bidWithExtraDeposit(manager1, 100);
        vm.roll(block.number + K - 1);
        hook.pokeAuction(key);

        (address mgr,,,) = hook.topBid(poolId);
        assertEq(mgr, address(0), "should not activate one block early");
    }

    function test_activation_happensExactlyAtKBlocks() public {
        _bidWithExtraDeposit(manager1, 100);
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        (address mgr,,,) = hook.topBid(poolId);
        assertEq(mgr, manager1, "should activate at exactly K blocks");
    }

    function test_activation_stillHappensWellAfterKBlocks() public {
        _bidWithExtraDeposit(manager1, 100);
        vm.roll(block.number + K + 1000);
        hook.pokeAuction(key);

        (address mgr,,,) = hook.topBid(poolId);
        assertEq(mgr, manager1, "a late poke should still activate the pending bid");
    }

    // --- expiry: exact rentDue == deposit boundary ---

    function test_expiry_exactBoundary_rentDueEqualsDepositExactly_expires() public {
        uint128 rent = 100 ether;
        uint128 deposit = rent * uint128(K); // covers exactly K blocks, no more
        vm.prank(manager1);
        hook.bid(key, rent, deposit, DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key); // activates, consuming 0 blocks of rent so far (lastAccrualBlock resets)

        vm.roll(block.number + K); // now exactly K more blocks elapse: rentDue == deposit
        hook.pokeAuction(key);

        (address mgr,,,) = hook.topBid(poolId);
        assertEq(mgr, address(0), "rentDue == deposit should expire the manager (>= check)");
    }

    function test_expiry_oneBlockBeforeBoundary_managerSurvivesWithZeroRunway() public {
        uint128 rent = 100 ether;
        uint128 deposit = rent * uint128(K);
        vm.prank(manager1);
        hook.bid(key, rent, deposit, DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        vm.roll(block.number + K - 1); // one block short of full depletion
        hook.pokeAuction(key);

        (address mgr,, uint128 remaining,) = hook.topBid(poolId);
        assertEq(mgr, manager1, "manager should still be active with rent for exactly one more block");
        assertEq(remaining, rent, "exactly one block of rent should remain");
    }

    function test_managerExpired_emitsEvent() public {
        uint128 rent = 100 ether;
        uint128 deposit = rent * uint128(K);
        vm.prank(manager1);
        hook.bid(key, rent, deposit, DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        vm.roll(block.number + K);
        vm.expectEmit(true, false, false, false);
        emit AmAmmAuction.ManagerExpired(poolId, manager1);
        hook.pokeAuction(key);
    }

    // --- same-block idempotency ---

    function test_pokeAuction_sameBlockTwice_doesNotDoubleAccrueRent() public {
        _bidWithExtraDeposit(manager1, 100 ether);
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        vm.roll(block.number + 5);
        hook.pokeAuction(key);
        (,, uint128 depositAfterFirst,) = hook.topBid(poolId);

        hook.pokeAuction(key); // same block again — accrual condition is block.number > last
        (,, uint128 depositAfterSecond,) = hook.topBid(poolId);

        assertEq(depositAfterFirst, depositAfterSecond, "a second poke in the same block should not re-accrue rent");
    }

    // --- permissionless poking ---

    function test_pokeAuction_callableByAnyAddress() public {
        _bidWithExtraDeposit(manager1, 100);
        vm.roll(block.number + K);

        vm.prank(stranger);
        hook.pokeAuction(key); // should not revert

        (address mgr,,,) = hook.topBid(poolId);
        assertEq(mgr, manager1, "a stranger's poke should still process the pending activation");
    }

    // --- refund of the outgoing *active* manager's leftover deposit on usurpation ---
    // (distinct from refunding an outbid *pending challenger*, covered elsewhere)

    function test_usurpation_refundsOutgoingActiveManagersLeftoverDeposit() public {
        uint128 rent = 100 ether;
        _bidWithExtraDeposit(manager1, rent);
        vm.roll(block.number + K);
        hook.pokeAuction(key);
        (,, uint128 depositAtActivation,) = hook.topBid(poolId);

        uint256 balBefore = token0.balanceOf(manager1);

        uint256 required = hook.minRequiredRent(key);
        _bidWithExtraDeposit(manager2, uint128(required));
        vm.roll(block.number + K); // exactly K more blocks of rent accrue before manager2 activates
        hook.pokeAuction(key); // manager2 usurps manager1

        uint256 balAfter = token0.balanceOf(manager1);
        uint256 expectedLeftover = depositAtActivation - (uint256(K) * rent);
        assertEq(balAfter - balBefore, expectedLeftover, "outgoing manager should get their remaining deposit back");

        (address mgr,,,) = hook.topBid(poolId);
        assertEq(mgr, manager2);
    }

    function test_usurpation_noRefundAttempted_whenNoOutgoingManager() public {
        // first-ever activation: oldManager is address(0), leftover is 0 — should not attempt
        // a transfer to address(0) and should not revert.
        _bidWithExtraDeposit(manager1, 100);
        vm.roll(block.number + K);
        hook.pokeAuction(key); // should succeed without a spurious transfer

        (address mgr,,,) = hook.topBid(poolId);
        assertEq(mgr, manager1);
    }

    // --- cooldown window boundary: <=cooldownWindow counts as rapid, >cooldownWindow does not ---

    function test_cooldown_exactlyAtWindowBoundary_stillCountsAsRapid() public {
        _bidWithExtraDeposit(manager1, 1000);
        vm.roll(block.number + K);
        hook.pokeAuction(key); // lastUsurpBlock set here, call this block A1

        uint256 required = hook.minRequiredRent(key);
        _bidWithExtraDeposit(manager2, uint128(required)); // placed at A1, so it can activate any time from A1+K on
        // poke exactly COOLDOWN blocks after A1 — sinceLastUsurp lands exactly on the boundary
        vm.roll(block.number + COOLDOWN);
        hook.pokeAuction(key);

        assertEq(hook.recentUsurpCount(poolId), 1, "sinceLastUsurp == cooldownWindow should count as rapid (<=)");
    }

    function test_cooldown_oneBlockPastWindow_doesNotCountAsRapid() public {
        _bidWithExtraDeposit(manager1, 1000);
        vm.roll(block.number + K);
        hook.pokeAuction(key); // lastUsurpBlock set here, call this block A1

        uint256 required = hook.minRequiredRent(key); // no escalation yet, so this is just the base increment
        _bidWithExtraDeposit(manager2, uint128(required)); // placed at A1
        // poke one block past the cooldown window measured from A1
        vm.roll(block.number + COOLDOWN + 1);
        hook.pokeAuction(key);

        assertEq(hook.recentUsurpCount(poolId), 0, "sinceLastUsurp > cooldownWindow should reset, not increment");
    }

    // --- first-ever activation is never treated as a "repeat", regardless of absolute block number ---

    function test_firstActivation_atLowAbsoluteBlockNumber_isNotTreatedAsRapid() public {
        // lastUsurpBlock defaults to 0; the guard is `lastUsurpBlock != 0`, not block.number itself,
        // so this must hold even when block.number is small enough that a naive "since block 0"
        // computation would appear to be well within the cooldown window.
        vm.roll(1);
        _bidWithExtraDeposit(manager1, 1000);
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        assertEq(hook.recentUsurpCount(poolId), 0, "the very first activation must never count as rapid");
    }
}
