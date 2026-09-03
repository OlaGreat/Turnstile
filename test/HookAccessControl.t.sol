// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Deployers} from "../lib/v4-core/test/utils/Deployers.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/types/PoolId.sol";
import {BalanceDelta} from "v4-core/types/BalanceDelta.sol";
import {LPFeeLibrary} from "v4-core/libraries/LPFeeLibrary.sol";
import {HookMiner} from "v4-periphery/test/shared/HookMiner.sol";

import {TurnstileHook} from "../src/TurnstileHook.sol";
import {BaseHook} from "../src/BaseHook.sol";
import {BareHook} from "./harness/BareHook.sol";

/// @notice BaseHook.sol sat at 15% coverage with real security-relevant paths untested: the
/// onlyPoolManager gate on every IHooks entry point, the constructor's on-chain address
/// validation, and the exact permission bitset the hook declares. These are the properties an
/// attacker would actually try to violate (call the hook directly, skip PoolManager, deploy at an
/// address that doesn't match the declared permissions), so they're worth testing directly rather
/// than only exercising them incidentally through the happy-path swap/liquidity tests.
contract HookAccessControlTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;

    TurnstileHook hook;
    PoolId poolId;

    uint48 constant K = 10;
    uint24 constant MAX_FEE = 100_000;
    uint256 constant COOLDOWN = 20;
    uint24 constant DEFAULT_FEE = 3000;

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
    }

    // --- onlyPoolManager: every entry point the PoolManager actually calls ---

    function test_beforeSwap_revertsWhenCalledDirectly_notByPoolManager() public {
        vm.prank(stranger);
        vm.expectRevert(BaseHook.NotPoolManager.selector);
        hook.beforeSwap(stranger, key, IPoolManager.SwapParams(true, -1, 0), bytes(""));
    }

    function test_afterRemoveLiquidity_revertsWhenCalledDirectly_notByPoolManager() public {
        vm.prank(stranger);
        vm.expectRevert(BaseHook.NotPoolManager.selector);
        hook.afterRemoveLiquidity(
            stranger, key, REMOVE_LIQUIDITY_PARAMS, BalanceDelta.wrap(0), BalanceDelta.wrap(0), bytes("")
        );
    }

    function test_unlockCallback_revertsWhenCalledDirectly_notByPoolManager() public {
        vm.prank(stranger);
        vm.expectRevert(BaseHook.NotPoolManager.selector);
        hook.unlockCallback(bytes(""));
    }

    function test_beforeSwap_succeedsWhenCalledByPoolManager() public {
        // sanity: the gate is specifically about the caller, not about beforeSwap being broken
        vm.prank(address(manager));
        hook.beforeSwap(stranger, key, IPoolManager.SwapParams(true, -1, 0), bytes(""));
    }

    // --- HookNotImplemented: any IHooks entry point this hook does not override ---

    function test_afterSwap_revertsWithHookNotImplemented_evenWhenCalledByPoolManager() public {
        // afterSwap is not in this hook's permission set, so PoolManager itself would never call
        // it, but calling it directly *as* the PoolManager still exercises BaseHook's own
        // default-revert fallback, proving an unimplemented callback fails closed rather than
        // silently succeeding if a permission bit were ever misconfigured.
        vm.prank(address(manager));
        vm.expectRevert(BaseHook.HookNotImplemented.selector);
        hook.afterSwap(stranger, key, IPoolManager.SwapParams(true, -1, 0), BalanceDelta.wrap(0), bytes(""));
    }

    function test_beforeInitialize_revertsWithHookNotImplemented() public {
        vm.prank(address(manager));
        vm.expectRevert(BaseHook.HookNotImplemented.selector);
        hook.beforeInitialize(stranger, key, 0);
    }

    function test_beforeAddLiquidity_revertsWithHookNotImplemented() public {
        vm.prank(address(manager));
        vm.expectRevert(BaseHook.HookNotImplemented.selector);
        hook.beforeAddLiquidity(stranger, key, LIQUIDITY_PARAMS, bytes(""));
    }

    function test_afterInitialize_revertsWithHookNotImplemented() public {
        vm.prank(address(manager));
        vm.expectRevert(BaseHook.HookNotImplemented.selector);
        hook.afterInitialize(stranger, key, 0, 0);
    }

    function test_afterAddLiquidity_revertsWithHookNotImplemented() public {
        vm.prank(address(manager));
        vm.expectRevert(BaseHook.HookNotImplemented.selector);
        hook.afterAddLiquidity(stranger, key, LIQUIDITY_PARAMS, BalanceDelta.wrap(0), BalanceDelta.wrap(0), bytes(""));
    }

    function test_beforeRemoveLiquidity_revertsWithHookNotImplemented() public {
        vm.prank(address(manager));
        vm.expectRevert(BaseHook.HookNotImplemented.selector);
        hook.beforeRemoveLiquidity(stranger, key, REMOVE_LIQUIDITY_PARAMS, bytes(""));
    }

    function test_beforeDonate_revertsWithHookNotImplemented() public {
        vm.prank(address(manager));
        vm.expectRevert(BaseHook.HookNotImplemented.selector);
        hook.beforeDonate(stranger, key, 0, 0, bytes(""));
    }

    function test_afterDonate_revertsWithHookNotImplemented() public {
        vm.prank(address(manager));
        vm.expectRevert(BaseHook.HookNotImplemented.selector);
        hook.afterDonate(stranger, key, 0, 0, bytes(""));
    }

    // --- the exact declared permission set ---

    function test_getHookPermissions_onlyBeforeSwapAndRemoveLiquidityDeltaAreSet() public view {
        Hooks.Permissions memory p = hook.getHookPermissions();
        assertTrue(p.beforeSwap, "beforeSwap must be enabled, it's how fees get applied");
        assertTrue(p.afterRemoveLiquidity, "afterRemoveLiquidity must be enabled, it's the withdrawal fee hook");
        assertTrue(p.afterRemoveLiquidityReturnDelta, "must be able to return the withdrawal fee as a delta");

        assertFalse(p.beforeInitialize);
        assertFalse(p.afterInitialize);
        assertFalse(p.beforeAddLiquidity);
        assertFalse(p.afterAddLiquidity);
        assertFalse(p.beforeRemoveLiquidity);
        assertFalse(p.afterSwap);
        assertFalse(p.beforeDonate);
        assertFalse(p.afterDonate);
        assertFalse(p.beforeSwapReturnDelta);
        assertFalse(p.afterSwapReturnDelta);
        assertFalse(p.afterAddLiquidityReturnDelta);
    }

    // --- constructor: the deployed address must actually encode the declared permissions ---

    function test_constructor_revertsWhenDeployedAddressDoesNotEncodePermissions() public {
        // a plain `new` (no CREATE2 salt mining) lands at whatever address this deployer's next
        // nonce happens to produce, for all practical purposes guaranteed not to have the exact
        // low-bit pattern beforeSwap/afterRemoveLiquidity/afterRemoveLiquidityReturnDelta require.
        // This should revert with Hooks.HookAddressNotValid(address); left as a generic
        // expectRevert (matching this repo's existing convention for a library's own revert type)
        // rather than pinning the exact selector+address encoding, which is brittle across
        // forge-std cheatcode versions.
        vm.expectRevert();
        new TurnstileHook(IPoolManager(address(manager)), K, MAX_FEE, COOLDOWN, DEFAULT_FEE, 0);
    }

    // --- immutables are stored exactly as constructed ---

    function test_immutables_matchConstructorArgs() public view {
        assertEq(hook.K(), K);
        assertEq(hook.maxFee(), MAX_FEE);
        assertEq(hook.cooldownWindow(), COOLDOWN);
        assertEq(hook.defaultFee(), DEFAULT_FEE);
        assertEq(hook.withdrawalFeeBps(), 0);
        assertEq(address(hook.poolManager()), address(manager));
    }

    // --- BaseHook's own default _beforeSwap/_afterRemoveLiquidity, unreachable through
    // TurnstileHook specifically since it overrides both ---

    function test_bareHook_beforeSwapDefault_revertsWithHookNotImplemented() public {
        bytes memory constructorArgs = abi.encode(manager);
        (address hookAddress, bytes32 salt) =
            HookMiner.find(address(this), 0, type(BareHook).creationCode, constructorArgs);
        BareHook bare = new BareHook{salt: salt}(IPoolManager(address(manager)));
        assertEq(address(bare), hookAddress, "bare hook address/flags mismatch");

        vm.prank(address(manager));
        vm.expectRevert(BaseHook.HookNotImplemented.selector);
        bare.beforeSwap(stranger, key, IPoolManager.SwapParams(true, -1, 0), bytes(""));
    }

    function test_bareHook_afterRemoveLiquidityDefault_revertsWithHookNotImplemented() public {
        bytes memory constructorArgs = abi.encode(manager);
        (address hookAddress, bytes32 salt) =
            HookMiner.find(address(this), 0, type(BareHook).creationCode, constructorArgs);
        BareHook bare = new BareHook{salt: salt}(IPoolManager(address(manager)));
        assertEq(address(bare), hookAddress, "bare hook address/flags mismatch");

        vm.prank(address(manager));
        vm.expectRevert(BaseHook.HookNotImplemented.selector);
        bare.afterRemoveLiquidity(
            stranger, key, REMOVE_LIQUIDITY_PARAMS, BalanceDelta.wrap(0), BalanceDelta.wrap(0), bytes("")
        );
    }
}
