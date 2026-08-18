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

/// @notice One hook deployment serves every pool that installs it — this proves auction state
/// (topBid, nextBid, escalation counters, fee) is fully keyed per-pool and a busy auction on one
/// pool has zero effect on another, independent pool using the same hook address.
contract MultiPoolIsolationTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;

    TurnstileHook hook;
    PoolKey keyB;
    PoolId poolIdA;
    PoolId poolIdB;

    uint48 constant K = 10;
    uint24 constant MAX_FEE = 100_000;
    uint256 constant COOLDOWN = 20;
    uint24 constant DEFAULT_FEE = 3000;

    address managerA = makeAddr("managerA");
    address managerB = makeAddr("managerB");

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
        require(address(hook) == hookAddress, "hook address/flags mismatch");

        // pool A: the pair Deployers wires up by default
        (key, poolIdA) = initPoolAndAddLiquidity(
            currency0, currency1, IHooks(address(hook)), LPFeeLibrary.DYNAMIC_FEE_FLAG, SQRT_PRICE_1_1
        );

        // pool B: a second, independent pair, same hook
        MockERC20 tokenC = new MockERC20("C", "C", 18);
        MockERC20 tokenD = new MockERC20("D", "D", 18);
        tokenC.mint(address(this), 2 ** 200);
        tokenD.mint(address(this), 2 ** 200);
        tokenC.approve(address(modifyLiquidityRouter), type(uint256).max);
        tokenD.approve(address(modifyLiquidityRouter), type(uint256).max);
        (Currency c0, Currency c1) = address(tokenC) < address(tokenD)
            ? (Currency.wrap(address(tokenC)), Currency.wrap(address(tokenD)))
            : (Currency.wrap(address(tokenD)), Currency.wrap(address(tokenC)));
        (keyB, poolIdB) = initPoolAndAddLiquidity(c0, c1, IHooks(address(hook)), LPFeeLibrary.DYNAMIC_FEE_FLAG, SQRT_PRICE_1_1);

        MockERC20(Currency.unwrap(key.currency0)).mint(managerA, 1_000_000 ether);
        vm.prank(managerA);
        MockERC20(Currency.unwrap(key.currency0)).approve(address(hook), type(uint256).max);

        MockERC20(Currency.unwrap(keyB.currency0)).mint(managerB, 1_000_000 ether);
        vm.prank(managerB);
        MockERC20(Currency.unwrap(keyB.currency0)).approve(address(hook), type(uint256).max);
    }

    function test_biddingOnPoolA_doesNotAffectPoolB() public {
        vm.prank(managerA);
        hook.bid(key, 1000, 1000 * K, DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        (address mgrA,,,) = hook.topBid(poolIdA);
        (address mgrB,,,) = hook.topBid(poolIdB);

        assertEq(mgrA, managerA, "pool A should have an active manager");
        assertEq(mgrB, address(0), "pool B must be untouched by pool A's auction");
        assertEq(hook.recentUsurpCount(poolIdA), 0);
        assertEq(hook.recentUsurpCount(poolIdB), 0);
    }

    function test_independentManagersAndFeesPerPool() public {
        vm.prank(managerA);
        hook.bid(key, 1000, 1000 * K, 500);
        vm.prank(managerB);
        hook.bid(keyB, 2000, 2000 * K, 9000);
        vm.roll(block.number + K);

        hook.pokeAuction(key);
        hook.pokeAuction(keyB);

        (address mgrA,,, uint24 feeA) = hook.topBid(poolIdA);
        (address mgrB,,, uint24 feeB) = hook.topBid(poolIdB);

        assertEq(mgrA, managerA);
        assertEq(mgrB, managerB);
        assertEq(feeA, 500);
        assertEq(feeB, 9000);
    }

    function test_escalationOnPoolA_doesNotEscalatePoolB() public {
        // two rapid usurpations on pool A only
        vm.prank(managerA);
        hook.bid(key, 1000, 1000 * K, DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        address managerA2 = makeAddr("managerA2");
        MockERC20(Currency.unwrap(key.currency0)).mint(managerA2, 1_000_000 ether);
        vm.prank(managerA2);
        MockERC20(Currency.unwrap(key.currency0)).approve(address(hook), type(uint256).max);

        uint256 required = hook.minRequiredRent(key);
        vm.prank(managerA2);
        hook.bid(key, uint128(required), uint128(required) * K, DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        assertEq(hook.recentUsurpCount(poolIdA), 1, "pool A should show one rapid repeat");
        assertEq(hook.recentUsurpCount(poolIdB), 0, "pool B's counter must be unaffected by pool A's activity");
    }
}
