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

import {TurnstileHook} from "../src/TurnstileHook.sol";

/// @notice Withdrawal-fee protection (am-AMM paper, Appendix B): a small fee charged to LPs on
/// removal, paid to the active manager, so LPs can't strategically withdraw the instant they see
/// volatility land but before the manager has a chance to arbitrage the pool back to true price.
/// We implement this as an explicit configurable rate rather than importing the paper's derived
/// formula — see the note in TurnstileHook.sol on why.
contract WithdrawalFeeTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;

    TurnstileHook hook;
    PoolId poolId;
    MockERC20 token0;
    MockERC20 token1;

    uint48 constant K = 10;
    uint24 constant MAX_FEE = 100_000;
    uint256 constant COOLDOWN = 20;
    uint24 constant DEFAULT_FEE = 3000;
    uint16 constant WITHDRAWAL_FEE_BPS = 10; // 0.10%

    address bidder = makeAddr("bidder");

    function setUp() public {
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();

        uint160 flags = uint160(Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG);
        bytes memory constructorArgs = abi.encode(manager, K, MAX_FEE, COOLDOWN, DEFAULT_FEE, WITHDRAWAL_FEE_BPS);
        (address hookAddress, bytes32 salt) =
            HookMiner.find(address(this), flags, type(TurnstileHook).creationCode, constructorArgs);

        hook = new TurnstileHook{salt: salt}(
            IPoolManager(address(manager)), K, MAX_FEE, COOLDOWN, DEFAULT_FEE, WITHDRAWAL_FEE_BPS
        );
        assertEq(address(hook), hookAddress, "hook address/flags mismatch");

        (key, poolId) = initPoolAndAddLiquidity(
            currency0, currency1, IHooks(address(hook)), LPFeeLibrary.DYNAMIC_FEE_FLAG, SQRT_PRICE_1_1
        );

        token0 = MockERC20(Currency.unwrap(currency0));
        token1 = MockERC20(Currency.unwrap(currency1));

        token0.mint(bidder, 1_000_000 ether);
        vm.prank(bidder);
        token0.approve(address(hook), type(uint256).max);
    }

    function _activateManager() internal {
        vm.prank(bidder);
        hook.bid(key, 1000, 1000 * K, DEFAULT_FEE);
        vm.roll(block.number + K);
        hook.pokeAuction(key);
    }

    function test_noManager_noWithdrawalFee() public {
        uint256 lpBal0Before = token0.balanceOf(address(this));
        uint256 lpBal1Before = token1.balanceOf(address(this));

        modifyLiquidityRouter.modifyLiquidity(key, REMOVE_LIQUIDITY_PARAMS, ZERO_BYTES);

        // full principal returned, no manager to collect a fee
        assertGt(token0.balanceOf(address(this)), lpBal0Before);
        assertGt(token1.balanceOf(address(this)), lpBal1Before);
    }

    function test_managerActive_withdrawalFeePaidToManager() public {
        _activateManager();

        uint256 managerBal0Before = token0.balanceOf(bidder);
        uint256 managerBal1Before = token1.balanceOf(bidder);

        modifyLiquidityRouter.modifyLiquidity(key, REMOVE_LIQUIDITY_PARAMS, ZERO_BYTES);

        uint256 managerBal0After = token0.balanceOf(bidder);
        uint256 managerBal1After = token1.balanceOf(bidder);

        assertGt(managerBal0After, managerBal0Before, "manager should receive a currency0 withdrawal fee");
        assertGt(managerBal1After, managerBal1Before, "manager should receive a currency1 withdrawal fee");
    }

    function test_managerActive_lpReceivesLessThanFullPrincipal() public {
        // baseline: remove the same liquidity with no manager active
        uint256 snapshot = vm.snapshotState();
        uint256 lpBal0NoFee;
        {
            modifyLiquidityRouter.modifyLiquidity(key, REMOVE_LIQUIDITY_PARAMS, ZERO_BYTES);
            lpBal0NoFee = token0.balanceOf(address(this));
        }
        vm.revertToState(snapshot);

        _activateManager();
        modifyLiquidityRouter.modifyLiquidity(key, REMOVE_LIQUIDITY_PARAMS, ZERO_BYTES);
        uint256 lpBal0WithFee = token0.balanceOf(address(this));

        assertLt(lpBal0WithFee, lpBal0NoFee, "LP should net less when a withdrawal fee is charged");
    }
}
