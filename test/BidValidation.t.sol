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

/// @notice Every input-validation branch in AmAmmAuction.bid(), each as its own named test:
/// one test per revert condition, plus the matching boundary case that should succeed. Order of
/// checks in bid() is fee -> rent -> deposit-vs-K -> deposit-multiple -> native-currency, so each
/// sad-path test is built to trip exactly one check while satisfying every check ahead of it.
contract BidValidationTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;

    TurnstileHook hook;
    PoolId poolId;
    MockERC20 token0;

    uint48 constant K = 10;
    uint24 constant MAX_FEE = 100_000; // 10%
    uint256 constant COOLDOWN = 20;
    uint24 constant DEFAULT_FEE = 3000;

    address bidder = makeAddr("bidder");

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
        token0.mint(bidder, 1_000_000 ether);
        vm.prank(bidder);
        token0.approve(address(hook), type(uint256).max);
    }

    // --- fee check ---

    function test_bid_revertsWhenFeeExceedsMax() public {
        vm.prank(bidder);
        vm.expectRevert(AmAmmAuction.FeeTooHigh.selector);
        hook.bid(key, 100, 100 * K, MAX_FEE + 1);
    }

    function test_bid_succeedsWhenFeeExactlyAtMax() public {
        vm.prank(bidder);
        hook.bid(key, 100, 100 * K, MAX_FEE);
        (address pending,,, uint24 fee) = hook.nextBid(poolId);
        assertEq(pending, bidder);
        assertEq(fee, MAX_FEE);
    }

    function test_bid_succeedsWithZeroFee() public {
        vm.prank(bidder);
        hook.bid(key, 100, 100 * K, 0);
        (,,, uint24 fee) = hook.nextBid(poolId);
        assertEq(fee, 0);
    }

    // --- rent check ---

    function test_bid_revertsWhenRentIsZero() public {
        vm.prank(bidder);
        vm.expectRevert(AmAmmAuction.RentIsZero.selector);
        hook.bid(key, 0, 0, DEFAULT_FEE);
    }

    function test_bid_succeedsWithRentOfOne() public {
        vm.prank(bidder);
        hook.bid(key, 1, uint128(K), DEFAULT_FEE);
        (address pending, uint128 rent,,) = hook.nextBid(poolId);
        assertEq(pending, bidder);
        assertEq(rent, 1);
    }

    // --- deposit-vs-K check ---

    function test_bid_revertsWhenDepositBelowKBlocksOfRent() public {
        uint128 rent = 100;
        vm.prank(bidder);
        vm.expectRevert(AmAmmAuction.DepositTooLow.selector);
        hook.bid(key, rent, rent * K - 1, DEFAULT_FEE);
    }

    function test_bid_succeedsWhenDepositExactlyKBlocksOfRent() public {
        uint128 rent = 100;
        vm.prank(bidder);
        hook.bid(key, rent, rent * K, DEFAULT_FEE);
        (,, uint128 deposit,) = hook.nextBid(poolId);
        assertEq(deposit, rent * K);
    }

    function test_bid_succeedsWithDepositWellAboveMinimum() public {
        uint128 rent = 100;
        vm.prank(bidder);
        hook.bid(key, rent, rent * K * 50, DEFAULT_FEE);
        (,, uint128 deposit,) = hook.nextBid(poolId);
        assertEq(deposit, rent * K * 50);
    }

    // --- deposit-multiple-of-rent check ---

    function test_bid_revertsWhenDepositNotMultipleOfRent() public {
        uint128 rent = 100;
        vm.prank(bidder);
        vm.expectRevert(AmAmmAuction.DepositNotMultipleOfRent.selector);
        hook.bid(key, rent, rent * K + 1, DEFAULT_FEE);
    }

    function test_bid_succeedsWhenDepositIsExactMultipleAboveMinimum() public {
        uint128 rent = 100;
        vm.prank(bidder);
        hook.bid(key, rent, rent * (K + 1), DEFAULT_FEE);
        (,, uint128 deposit,) = hook.nextBid(poolId);
        assertEq(deposit, rent * (K + 1));
    }

    function test_bid_revertsWhenRentDoesNotDivideDepositEvenly_oddRent() public {
        uint128 rent = 3;
        // 3 * K = 30 is the floor; 31 is not a multiple of 3
        vm.prank(bidder);
        vm.expectRevert(AmAmmAuction.DepositNotMultipleOfRent.selector);
        hook.bid(key, rent, 31, DEFAULT_FEE);
    }

    // --- native currency check ---

    function test_bid_revertsWhenCurrency0IsNative() public {
        PoolKey memory nativeKey = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: currency1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(address(hook))
        });
        vm.prank(bidder);
        vm.expectRevert(AmAmmAuction.NativeCurrencyNotSupported.selector);
        hook.bid(nativeKey, 100, 100 * K, DEFAULT_FEE);
    }

    // --- BidTooLow (post-unlock check against the live floor) ---

    function test_bid_revertsWhenBelowCurrentMinimum_firstBidder() public {
        // with no manager and no challenger, floor is 0 and any positive rent qualifies —
        // BidTooLow can only fire once *something* has already set a floor.
        vm.prank(bidder);
        hook.bid(key, 1, uint128(K), DEFAULT_FEE);

        address second = makeAddr("second");
        token0.mint(second, 1_000_000 ether);
        vm.startPrank(second);
        token0.approve(address(hook), type(uint256).max);
        vm.expectRevert(AmAmmAuction.BidTooLow.selector);
        hook.bid(key, 1, uint128(K), DEFAULT_FEE); // same rent as the existing challenger — too low
        vm.stopPrank();
    }

    function test_bid_succeedsWhenExactlyAtRequiredMinimum() public {
        vm.prank(bidder);
        hook.bid(key, 1000, 1000 * K, DEFAULT_FEE);

        uint256 required = hook.minRequiredRent(key);
        address second = makeAddr("second");
        token0.mint(second, 1_000_000 ether);
        vm.startPrank(second);
        token0.approve(address(hook), type(uint256).max);
        hook.bid(key, uint128(required), uint128(required) * K, DEFAULT_FEE);
        vm.stopPrank();

        (address pending,,,) = hook.nextBid(poolId);
        assertEq(pending, second);
    }

    function test_bid_revertsWhenOneBelowRequiredMinimum() public {
        vm.prank(bidder);
        hook.bid(key, 1000, 1000 * K, DEFAULT_FEE);

        uint256 required = hook.minRequiredRent(key);
        address second = makeAddr("second");
        token0.mint(second, 1_000_000 ether);
        vm.startPrank(second);
        token0.approve(address(hook), type(uint256).max);
        vm.expectRevert(AmAmmAuction.BidTooLow.selector);
        hook.bid(key, uint128(required) - 1, (uint128(required) - 1) * K, DEFAULT_FEE);
        vm.stopPrank();
    }

    // --- check ordering: earlier checks fire before later ones on doubly-invalid input ---

    function test_bid_feeCheckFiresBeforeRentCheck_whenBothInvalid() public {
        vm.prank(bidder);
        vm.expectRevert(AmAmmAuction.FeeTooHigh.selector);
        hook.bid(key, 0, 0, MAX_FEE + 1);
    }

    function test_bid_rentCheckFiresBeforeDepositCheck_whenBothInvalid() public {
        vm.prank(bidder);
        vm.expectRevert(AmAmmAuction.RentIsZero.selector);
        hook.bid(key, 0, 5, DEFAULT_FEE);
    }

    function test_bid_depositTooLowFiresBeforeMultipleCheck_whenBothInvalid() public {
        // deposit=1 is both below K*rent AND not a multiple of rent=100 — DepositTooLow must win
        vm.prank(bidder);
        vm.expectRevert(AmAmmAuction.DepositTooLow.selector);
        hook.bid(key, 100, 1, DEFAULT_FEE);
    }
}
