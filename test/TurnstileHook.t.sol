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

contract TurnstileHookTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;

    TurnstileHook hook;
    PoolId poolId;
    MockERC20 token0;

    uint48 constant K = 10; // activation delay, in blocks (short, for fast tests)
    uint24 constant MAX_FEE = 100_000; // 10% cap
    uint256 constant COOLDOWN = 20; // blocks within which a repeat usurpation is "rapid"
    uint24 constant DEFAULT_FEE = 3000; // 0.30%, applies when no manager is active

    address manager1 = makeAddr("manager1");
    address manager2 = makeAddr("manager2");
    address manager3 = makeAddr("manager3");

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
        address[3] memory bidders = [manager1, manager2, manager3];
        for (uint256 i = 0; i < 3; i++) {
            token0.mint(bidders[i], 1_000_000 ether);
            vm.prank(bidders[i]);
            token0.approve(address(hook), type(uint256).max);
        }
    }

    function _bid(address bidder, uint128 rent, uint24 fee) internal {
        vm.prank(bidder);
        hook.bid(key, rent, rent * K, fee);
    }

    // --- basic auction lifecycle ---

    function test_noManager_defaultFeeIsActive() public view {
        (address mgr,,,) = hook.topBid(poolId);
        assertEq(mgr, address(0));
    }

    function test_bid_isPendingUntilKBlocksPass() public {
        _bid(manager1, 100, DEFAULT_FEE);

        (address mgrBefore,,,) = hook.topBid(poolId);
        assertEq(mgrBefore, address(0), "should not be active yet");

        (address pending,,,) = hook.nextBid(poolId);
        assertEq(pending, manager1);

        vm.roll(block.number + K);
        hook.pokeAuction(key);

        (address mgrAfter,,, uint24 fee) = hook.topBid(poolId);
        assertEq(mgrAfter, manager1);
        assertEq(fee, DEFAULT_FEE);
    }

    function test_swap_triggersActivationAndAppliesManagerFee() public {
        uint24 managerFee = 500; // 0.05%, cheaper than default — manager undercutting to win volume
        _bid(manager1, 100, managerFee);
        vm.roll(block.number + K);

        // a swap (rather than an explicit poke) should also process the pending activation
        swap(key, true, -1e15, ZERO_BYTES);

        (address mgr,,, uint24 fee) = hook.topBid(poolId);
        assertEq(mgr, manager1);
        assertEq(fee, managerFee);
    }

    function test_manager_canUpdateFee() public {
        _bid(manager1, 100, DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        vm.prank(manager1);
        hook.setFee(key, 1000);

        (,,, uint24 fee) = hook.topBid(poolId);
        assertEq(fee, 1000);
    }

    function test_setFee_revertsForNonManager() public {
        _bid(manager1, 100, DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        vm.prank(manager2);
        vm.expectRevert(AmAmmAuction.NotManager.selector);
        hook.setFee(key, 1000);
    }

    // --- rent accrual and expiry ---

    function test_rentAccrual_depletesDepositAndDonatesToPool() public {
        _bid(manager1, 100 ether, DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        (,, uint128 depositBefore,) = hook.topBid(poolId);

        vm.roll(block.number + 5);
        uint256 hookBalBefore = token0.balanceOf(address(hook));
        hook.pokeAuction(key);
        uint256 hookBalAfter = token0.balanceOf(address(hook));

        (,, uint128 depositAfter,) = hook.topBid(poolId);
        assertEq(depositBefore - depositAfter, 5 * 100 ether, "rent for 5 blocks should accrue");
        assertEq(hookBalBefore - hookBalAfter, 5 * 100 ether, "accrued rent should leave the hook via donate");
    }

    function test_managerExpires_whenDepositRunsOut() public {
        uint128 rent = 100 ether;
        uint128 deposit = rent * K; // exactly the minimum, no extra runway
        vm.prank(manager1);
        hook.bid(key, rent, deposit, DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        // deposit only covers K blocks of rent; roll well past that
        vm.roll(block.number + K + 5);
        hook.pokeAuction(key);

        (address mgr,,,) = hook.topBid(poolId);
        assertEq(mgr, address(0), "manager should have expired once deposit ran out");
    }

    // --- the rent-velocity throttle: Turnstile's core contribution ---

    function test_escalation_rapidRepeatUsurpation_requiresEscalatedBid() public {
        // manager1 wins the seat
        _bid(manager1, 1000, DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);
        assertEq(hook.recentUsurpCount(poolId), 0, "first activation is not a 'repeat'");

        // manager2 outbids with just the base +10% increment and wins — this usurpation lands
        // within the cooldown window of the first, so it counts as the first "rapid" repeat
        uint256 required1 = hook.minRequiredRent(key);
        _bid(manager2, uint128(required1), DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        (address mgr2,,,) = hook.topBid(poolId);
        assertEq(mgr2, manager2);
        assertEq(hook.recentUsurpCount(poolId), 1, "second activation within the cooldown window is rapid");

        // manager3 tries to usurp again quickly with only the *naive* base increment over
        // manager2's rent — this should be rejected, since the throttle now requires more
        uint256 naiveIncrement = required1 + (required1 * hook.MIN_INCREMENT_BPS()) / 10_000;
        vm.prank(manager3);
        vm.expectRevert(AmAmmAuction.BidTooLow.selector);
        hook.bid(key, uint128(naiveIncrement), uint128(naiveIncrement) * K, DEFAULT_FEE);

        // the actual escalated minimum, however, is accepted
        uint256 required2 = hook.minRequiredRent(key);
        assertGt(required2, naiveIncrement, "escalated requirement must exceed the naive increment");
        _bid(manager3, uint128(required2), DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        (address mgr3,,,) = hook.topBid(poolId);
        assertEq(mgr3, manager3);
        assertEq(hook.recentUsurpCount(poolId), 2, "escalation compounds with each rapid repeat");
    }

    function test_noEscalation_afterCooldownWindowElapses() public {
        // manager1 wins the seat
        _bid(manager1, 1000, DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        // manager2 waits out the full cooldown window before challenging
        vm.roll(block.number + COOLDOWN + 1);
        uint256 required = hook.minRequiredRent(key);
        uint256 baseIncrement = 1000 + (1000 * hook.MIN_INCREMENT_BPS()) / 10_000;
        assertEq(required, baseIncrement, "no escalation should apply after the cooldown window has passed");

        _bid(manager2, uint128(required), DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        assertEq(hook.recentUsurpCount(poolId), 0, "usurpation outside the cooldown window resets the counter");
    }

    function test_outbiddingPendingChallenger_refundsThem() public {
        _bid(manager1, 1000, DEFAULT_FEE);

        uint256 balBefore = token0.balanceOf(manager1);
        uint256 required = hook.minRequiredRent(key);
        _bid(manager2, uint128(required) + 500, DEFAULT_FEE);
        uint256 balAfter = token0.balanceOf(manager1);

        assertEq(balAfter - balBefore, uint256(1000) * K, "outbid challenger should be refunded in full");

        (address pending,,,) = hook.nextBid(poolId);
        assertEq(pending, manager2);
    }
}
