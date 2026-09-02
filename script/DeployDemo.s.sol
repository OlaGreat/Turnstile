// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/types/PoolId.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {LPFeeLibrary} from "v4-core/libraries/LPFeeLibrary.sol";
import {PoolModifyLiquidityTest} from "v4-core/test/PoolModifyLiquidityTest.sol";
import {PoolSwapTest} from "v4-core/test/PoolSwapTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {HookMiner} from "v4-periphery/test/shared/HookMiner.sol";

import {TurnstileHook} from "../src/TurnstileHook.sol";

/// @notice A SEPARATE deployment from script/Deploy.s.sol, tuned for live demo recording rather
/// than production use. The real deployment uses K=300 (~1hr activation delay) and a ~2hr
/// cooldown window, which is correct for mainnet but makes a live on-camera demo of the
/// escalation throttle impractical within a short video. This script deploys the identical
/// contract with K=1 (~12s, one block, the practical minimum: K=0 would set the minimum deposit
/// to rent*0=0, so a manager's deposit would be depleted the instant any block passed) and a
/// 30-block (~6min) cooldown window, giving comfortable room to narrate each step on camera
/// without the cooldown lapsing before the naive-rebid step is reached.
///
/// This is NOT the canonical submission deployment, see README for that one. Token names are
/// suffixed "-DEMO" so the two are never confused on a block explorer.
///
/// Usage (Sepolia):
///   forge script script/DeployDemo.s.sol:DeployDemo --rpc-url $SEPOLIA_RPC_URL \
///     --private-key $PRIVATE_KEY --broadcast --verify -vvvv
contract DeployDemo is Script {
    using PoolIdLibrary for PoolKey;

    address constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;

    // --- demo-tuned auction parameters (compare to script/Deploy.s.sol's production values) ---
    uint48 constant K = 1; // ~12 seconds, one block, the practical minimum (see note above)
    uint24 constant MAX_FEE = 100_000; // 10% manager fee cap, same as production
    uint256 constant COOLDOWN_WINDOW = 30; // ~6 minutes: repeat usurpations within this window escalate
    uint24 constant DEFAULT_FEE = 3000; // 0.30%, applies while no manager is active
    uint16 constant WITHDRAWAL_FEE_BPS = 10; // 0.10%, paid to the active manager on LP removal

    function run() external {
        address poolManagerAddr = vm.envAddress("POOL_MANAGER");
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);

        console2.log("Deployer:", deployer);
        console2.log("PoolManager:", poolManagerAddr);

        vm.startBroadcast(deployerKey);

        MockERC20 tokenA = new MockERC20("Turnstile Demo A (fast)", "TSA-DEMO", 18);
        MockERC20 tokenB = new MockERC20("Turnstile Demo B (fast)", "TSB-DEMO", 18);
        tokenA.mint(deployer, 1_000_000 ether);
        tokenB.mint(deployer, 1_000_000 ether);

        (Currency currency0, Currency currency1) = address(tokenA) < address(tokenB)
            ? (Currency.wrap(address(tokenA)), Currency.wrap(address(tokenB)))
            : (Currency.wrap(address(tokenB)), Currency.wrap(address(tokenA)));

        console2.log("currency0 (rent-denominated):", Currency.unwrap(currency0));
        console2.log("currency1:", Currency.unwrap(currency1));

        uint160 flags = uint160(
            Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG
        );
        bytes memory constructorArgs =
            abi.encode(IPoolManager(poolManagerAddr), K, MAX_FEE, COOLDOWN_WINDOW, DEFAULT_FEE, WITHDRAWAL_FEE_BPS);
        (address hookAddress, bytes32 salt) =
            HookMiner.find(CREATE2_DEPLOYER, flags, type(TurnstileHook).creationCode, constructorArgs);

        TurnstileHook hook = new TurnstileHook{salt: salt}(
            IPoolManager(poolManagerAddr), K, MAX_FEE, COOLDOWN_WINDOW, DEFAULT_FEE, WITHDRAWAL_FEE_BPS
        );
        require(address(hook) == hookAddress, "CREATE2 address mismatch");
        console2.log("TurnstileHook (demo) deployed at:", address(hook));

        PoolModifyLiquidityTest modifyLiquidityRouter = new PoolModifyLiquidityTest(IPoolManager(poolManagerAddr));
        PoolSwapTest swapRouter = new PoolSwapTest(IPoolManager(poolManagerAddr));
        console2.log("ModifyLiquidityRouter:", address(modifyLiquidityRouter));
        console2.log("SwapRouter:", address(swapRouter));

        tokenA.approve(address(modifyLiquidityRouter), type(uint256).max);
        tokenB.approve(address(modifyLiquidityRouter), type(uint256).max);
        tokenA.approve(address(swapRouter), type(uint256).max);
        tokenB.approve(address(swapRouter), type(uint256).max);

        PoolKey memory key = PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(address(hook))
        });

        uint160 sqrtPriceX96_1_1 = 79228162514264337593543950336; // 1:1 price
        IPoolManager(poolManagerAddr).initialize(key, sqrtPriceX96_1_1);
        console2.log("Pool initialized, id:");
        console2.logBytes32(PoolId.unwrap(key.toId()));

        modifyLiquidityRouter.modifyLiquidity(
            key,
            IPoolManager.ModifyLiquidityParams({
                tickLower: -600,
                tickUpper: 600,
                liquidityDelta: 50 ether,
                salt: bytes32(0)
            }),
            bytes("")
        );
        console2.log("Seed liquidity added.");

        vm.stopBroadcast();

        console2.log("--- Demo deployment summary ---");
        console2.log("Hook (demo, K=1/cooldown=30):", address(hook));
        console2.log("Token A:", address(tokenA));
        console2.log("Token B:", address(tokenB));
        console2.log("ModifyLiquidityRouter:", address(modifyLiquidityRouter));
        console2.log("SwapRouter:", address(swapRouter));
    }
}
