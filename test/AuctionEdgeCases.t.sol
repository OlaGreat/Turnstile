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

/// @notice A few remaining gaps found on a second read of the contracts: a branch in the
/// withdrawal-fee guard that was never independently exercised, chained challenger refunds
/// (outbidding an outbid, not just one level deep), a completely untouched pool, and event
/// payload correctness (existing tests check resulting state, not what got emitted along the way,
/// which is what an off-chain indexer or the frontend actually listens to).
contract AuctionEdgeCasesTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;

    TurnstileHook hook;
    PoolId poolId;
    MockERC20 token0;
    MockERC20 token1;

    uint48 constant K = 10;
    uint24 constant MAX_FEE = 100_000;
    uint256 constant COOLDOWN = 20;
    uint24 constant DEFAULT_FEE = 3000;

    address manager1 = makeAddr("manager1");
    address manager2 = makeAddr("manager2");
    address manager3 = makeAddr("manager3");

    function _deploy(uint16 withdrawalFeeBps) internal {
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();

        uint160 flags = uint160(
            Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG
        );
        bytes memory constructorArgs = abi.encode(manager, K, MAX_FEE, COOLDOWN, DEFAULT_FEE, withdrawalFeeBps);
        (address hookAddress, bytes32 salt) =
            HookMiner.find(address(this), flags, type(TurnstileHook).creationCode, constructorArgs);

        hook = new TurnstileHook{salt: salt}(
            IPoolManager(address(manager)), K, MAX_FEE, COOLDOWN, DEFAULT_FEE, withdrawalFeeBps
        );
        assertEq(address(hook), hookAddress, "hook address/flags mismatch");

        (key, poolId) = initPoolAndAddLiquidity(
            currency0, currency1, IHooks(address(hook)), LPFeeLibrary.DYNAMIC_FEE_FLAG, SQRT_PRICE_1_1
        );

        token0 = MockERC20(Currency.unwrap(currency0));
        token1 = MockERC20(Currency.unwrap(currency1));
        address[3] memory bidders = [manager1, manager2, manager3];
        for (uint256 i = 0; i < 3; i++) {
            token0.mint(bidders[i], 1_000_000 ether);
            vm.prank(bidders[i]);
            token0.approve(address(hook), type(uint256).max);
        }
    }

    // --- withdrawal fee: the OR's second operand, isolated from "no manager" ---

    function test_afterRemoveLiquidity_zeroFeeBps_noFeeChargedEvenWithActiveManager() public {
        _deploy(0); // withdrawalFeeBps=0, distinct from "no manager active": same code path, different reason

        vm.prank(manager1);
        hook.bid(key, 1000, 1000 * K, DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        uint256 managerBalBefore = token0.balanceOf(manager1);
        modifyLiquidityRouter.modifyLiquidity(key, REMOVE_LIQUIDITY_PARAMS, ZERO_BYTES);
        assertEq(token0.balanceOf(manager1), managerBalBefore, "a 0bps fee should transfer nothing to the manager");
    }

    // --- chained challenger outbids: not just one level of refund ---

    function test_chainedOutbids_eachChallengerRefundedInFull_beforeActivation() public {
        _deploy(0);

        vm.prank(manager1);
        hook.bid(key, 1000, 1000 * K, DEFAULT_FEE);

        uint256 required2 = hook.minRequiredRent(key);
        uint256 bal1Before = token0.balanceOf(manager1);
        vm.prank(manager2);
        hook.bid(key, uint128(required2), uint128(required2) * K, DEFAULT_FEE);
        assertEq(token0.balanceOf(manager1) - bal1Before, uint256(1000) * K, "manager1 refunded after being outbid");

        uint256 required3 = hook.minRequiredRent(key);
        uint256 bal2Before = token0.balanceOf(manager2);
        vm.prank(manager3);
        hook.bid(key, uint128(required3), uint128(required3) * K, DEFAULT_FEE);
        assertEq(
            token0.balanceOf(manager2) - bal2Before,
            uint256(required2) * K,
            "manager2 refunded after being outbid in turn"
        );

        (address pending,,,) = hook.nextBid(poolId);
        assertEq(pending, manager3, "only the final, highest challenger should remain pending");

        vm.roll(block.number + K);
        hook.pokeAuction(key);
        (address active,,,) = hook.topBid(poolId);
        assertEq(active, manager3, "the surviving challenger should be the one who activates");
    }

    // --- a pool nobody has ever interacted with ---

    function test_pokeAuction_onVirginPool_doesNotRevertAndChangesNoState() public {
        _deploy(0);

        hook.pokeAuction(key); // should be a safe no-op

        (address mgr,,,) = hook.topBid(poolId);
        (address pending,,,) = hook.nextBid(poolId);
        assertEq(mgr, address(0));
        assertEq(pending, address(0));
        assertEq(hook.recentUsurpCount(poolId), 0);
    }

    function test_minRequiredRent_onVirginPool_isOne() public {
        _deploy(0);
        assertEq(hook.minRequiredRent(key), 1);
    }

    // --- event payloads, not just resulting state ---

    function test_bid_emitsBidEventWithExactPayload() public {
        _deploy(0);
        vm.expectEmit(true, true, false, true);
        emit AmAmmAuction.Bid_(poolId, manager1, 1000, 1000 * K, DEFAULT_FEE);
        vm.prank(manager1);
        hook.bid(key, 1000, 1000 * K, DEFAULT_FEE);
    }

    function test_activation_emitsUsurpedEventWithOldAndNewManager() public {
        _deploy(0);
        vm.prank(manager1);
        hook.bid(key, 1000, 1000 * K, DEFAULT_FEE);
        vm.roll(block.number + K);

        vm.expectEmit(true, true, true, true);
        emit AmAmmAuction.Usurped(poolId, address(0), manager1, 0);
        hook.pokeAuction(key);
    }

    function test_secondActivation_usurpedEventCarriesPreviousManagerAsOld() public {
        _deploy(0);
        // extra deposit buffer: the bare K-block minimum would fully deplete during the K blocks
        // that elapse below before manager2 activates, expiring manager1 first and making this
        // test accidentally assert a first-activation event instead of a real usurpation
        vm.prank(manager1);
        hook.bid(key, 1000, 1000 * K * 10, DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        uint256 required = hook.minRequiredRent(key);
        vm.prank(manager2);
        hook.bid(key, uint128(required), uint128(required) * K, DEFAULT_FEE);
        vm.roll(block.number + K);

        vm.expectEmit(true, true, true, true);
        emit AmAmmAuction.Usurped(poolId, manager1, manager2, 1);
        hook.pokeAuction(key);
    }
}
