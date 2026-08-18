// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Deployers} from "../lib/v4-core/test/utils/Deployers.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {PoolId, PoolIdLibrary} from "v4-core/types/PoolId.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {LPFeeLibrary} from "v4-core/libraries/LPFeeLibrary.sol";
import {HookMiner} from "v4-periphery/test/shared/HookMiner.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolSwapTest} from "v4-core/test/PoolSwapTest.sol";

import {TurnstileHook} from "../src/TurnstileHook.sol";
import {ReentrantToken} from "./mocks/ReentrantToken.sol";

/// @notice Proves a currency0 with transfer hooks (e.g. ERC777-style) can't reenter the auction
/// mid-callback — not because of anything in AmAmmAuction itself, but because PoolManager only
/// permits one unlock() session at a time, globally. Any reentrant call that would reach
/// beforeSwap (a fresh swap, modifyLiquidity, anything routed through the manager) has to go
/// through unlock() itself, which reverts with AlreadyUnlocked() while our own session is still
/// open. This test exists to keep that guarantee honest under future changes — the accounting
/// still follows checks-effects-interactions as defense-in-depth, since correctness shouldn't
/// rest solely on a dependency's locking behavior, but the reentrancy class itself is closed by
/// the platform, not by us.
contract ReentrancyTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;

    TurnstileHook hook;
    PoolId poolId;
    ReentrantToken rtoken;
    MockERC20 other;

    uint48 constant K = 10;
    uint24 constant MAX_FEE = 100_000;
    uint256 constant COOLDOWN = 20;
    uint24 constant DEFAULT_FEE = 3000;

    address bidderAddr = makeAddr("bidder");

    function setUp() public {
        deployFreshManagerAndRouters();

        // currency0 must be the reentrant token, since rent is denominated in currency0 — retry
        // deploying the counterpart until it sorts above (CREATE addresses aren't orderable by
        // deploy sequence, so this is the simplest reliable way to pin the ordering).
        rtoken = new ReentrantToken();
        for (uint256 i = 0; i < 20 && address(other) == address(0); i++) {
            MockERC20 candidate = new MockERC20("Other", "OTH", 18);
            if (address(candidate) > address(rtoken)) other = candidate;
        }
        require(address(other) != address(0), "could not sort reentrant token as currency0");

        currency0 = Currency.wrap(address(rtoken));
        currency1 = Currency.wrap(address(other));

        rtoken.mint(address(this), 2 ** 200);
        other.mint(address(this), 2 ** 200);
        rtoken.approve(address(modifyLiquidityRouter), type(uint256).max);
        other.approve(address(modifyLiquidityRouter), type(uint256).max);
        rtoken.approve(address(swapRouter), type(uint256).max);
        other.approve(address(swapRouter), type(uint256).max);

        uint160 flags = uint160(
            Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG
        );
        bytes memory constructorArgs = abi.encode(manager, K, MAX_FEE, COOLDOWN, DEFAULT_FEE, uint16(0));
        (address hookAddress, bytes32 salt) =
            HookMiner.find(address(this), flags, type(TurnstileHook).creationCode, constructorArgs);
        hook = new TurnstileHook{salt: salt}(IPoolManager(address(manager)), K, MAX_FEE, COOLDOWN, DEFAULT_FEE, 0);
        require(address(hook) == hookAddress, "hook address/flags mismatch");

        (key, poolId) =
            initPoolAndAddLiquidity(currency0, currency1, IHooks(address(hook)), LPFeeLibrary.DYNAMIC_FEE_FLAG, SQRT_PRICE_1_1);

        rtoken.mint(bidderAddr, 1_000_000 ether);
        vm.prank(bidderAddr);
        rtoken.approve(address(hook), type(uint256).max);

        // the reentrant call below is made BY the token contract itself (it's the one invoking
        // `.call()` inside `transfer`), so the router sees `rtoken` as the swapper — fund and
        // approve it as one so the reentrant swap actually settles instead of reverting.
        rtoken.mint(address(rtoken), 1000);
        vm.prank(address(rtoken));
        rtoken.approve(address(swapRouter), type(uint256).max);
    }

    /// @dev A tiny zeroForOne swap against the router directly, used as the reentrant call: it
    /// re-enters beforeSwap and therefore _updateAuction, without going through our own
    /// `_unlock` (so PoolManager's can't-nest-unlock guard doesn't block it — the router opens
    /// its own fresh unlock session, which IS allowed once our outer session's donate/sync/
    /// settle sequence is between calls).
    function _reentrantSwapCalldata() internal view returns (bytes memory) {
        return abi.encodeCall(
            PoolSwapTest.swap,
            (
                key,
                IPoolManager.SwapParams({zeroForOne: true, amountSpecified: -1, sqrtPriceLimitX96: MIN_PRICE_LIMIT}),
                PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
                bytes("")
            )
        );
    }

    function test_reentrantSwapDuringDonate_blockedByPoolManagerLock() public {
        vm.prank(bidderAddr);
        hook.bid(key, 100 ether, 100 ether * K, DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);

        (,, uint128 depositAfterActivation,) = hook.topBid(poolId);

        // arm the token to attempt a swap the *next* time it's transferred — which will happen
        // inside _donate, when this poke's own rent accrual pays out
        rtoken.setReentry(address(swapRouter), _reentrantSwapCalldata());

        vm.roll(block.number + 3);
        // the reentrant swap attempts its own unlock() while ours is still open, and PoolManager
        // rejects that outright — the revert propagates all the way up through our poke
        vm.expectRevert(); // IPoolManager.AlreadyUnlocked()
        hook.pokeAuction(key);

        // confirm the whole call reverted cleanly: no partial state change from the aborted poke
        (,, uint128 depositAfterFailedPoke,) = hook.topBid(poolId);
        assertEq(depositAfterFailedPoke, depositAfterActivation, "a reverted poke must leave state untouched");
    }
}
