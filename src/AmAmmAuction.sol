// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/types/PoolId.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title AmAmmAuction
/// @notice Implements the am-AMM Harberger-lease manager auction (Adams, Moallemi, Reynolds,
/// Robinson — "am-AMM: An Auction-Managed Automated Market Maker", arXiv:2403.03367) for a
/// single pool, denominated in the pool's currency0.
///
/// Turnstile's addition on top of the paper's mechanism: a rent-velocity throttle. The paper's
/// own Discussion section names the risk this targets ("the pool manager's ability to
/// effectively trade on the pool with zero spread exacerbates the sandwich attack problem") but
/// leaves it unaddressed, and the reference implementation the paper cites (BidDog, Bunni) has
/// no protection against the same party holding manager rights epoch after epoch. Rather than a
/// same-address cooldown — which Macpherson ("Do backrun auctions protect traders?",
/// arXiv:2401.08302, Remark 1.2) explicitly notes "would carry little water in practice" against
/// Sybil/collusion — the throttle scales the minimum rebid required to reclaim manager rights
/// with how recently the position last changed hands, independent of bidder identity. Maintaining
/// de facto continuous control costs escalating real capital even across fresh wallets.
///
/// Rent accrual donates to the PoolManager, which is only callable while the PoolManager is
/// mid-`unlock()`. A swap already runs inside that session, so beforeSwap calls `_updateAuction`
/// directly. Every other entry point here (bid, setFee, deposit management, a standalone poke)
/// is a fresh top-level call, so each opens its own unlock session via `_unlock`, implemented by
/// the concrete hook, and the real work happens in `_onUnlock`'s dispatch.
abstract contract AmAmmAuction {
    using PoolIdLibrary for PoolKey;
    using SafeERC20 for IERC20;

    struct Bid {
        address manager;
        uint128 rent; // per-block rent, denominated in key.currency0
        uint128 deposit; // remaining deposit, denominated in key.currency0
        uint24 fee; // swap fee this manager has set, in v4's 1e6 units
    }

    enum Action {
        Bid,
        SetFee,
        TopUp,
        Withdraw,
        Poke
    }

    error FeeTooHigh();
    error RentIsZero();
    error DepositTooLow();
    error DepositNotMultipleOfRent();
    error BidTooLow();
    error NotManager();
    error NativeCurrencyNotSupported();
    error WithdrawalBelowMinDeposit();

    event Bid_(PoolId indexed poolId, address indexed bidder, uint128 rent, uint128 deposit, uint24 fee);
    event Usurped(PoolId indexed poolId, address indexed oldManager, address indexed newManager, uint32 recentUsurpCount);
    event RentAccrued(PoolId indexed poolId, uint256 amount);
    event FeeUpdated(PoolId indexed poolId, uint24 newFee);
    event ManagerExpired(PoolId indexed poolId, address indexed manager);

    /// @notice blocks of delay between a winning bid and it becoming the active manager.
    /// Named to match the am-AMM paper's own notation for this parameter, not a style oversight.
    uint48 public immutable K;
    /// @notice cap on the swap fee a manager may set, in v4's 1e6 units
    uint24 public immutable maxFee;
    /// @notice window, in blocks, within which a repeat usurpation is considered "rapid"
    uint256 public immutable cooldownWindow;
    /// @notice minimum required rent increase over the current top bid, in bps
    uint256 public constant MIN_INCREMENT_BPS = 1000; // 10%
    /// @notice additional required increment per recent rapid usurpation, in bps, compounding
    /// linearly with recentUsurpCount — the rent-velocity throttle
    uint256 public constant ESCALATION_BPS_PER_REPEAT = 5000; // +50% of the base increment, per repeat

    mapping(PoolId => Bid) public topBid;
    mapping(PoolId => Bid) public nextBid;
    mapping(PoolId => uint48) public nextActivationBlock;
    mapping(PoolId => uint48) public lastAccrualBlock;
    mapping(PoolId => uint48) public lastUsurpBlock;
    mapping(PoolId => uint32) public recentUsurpCount;

    constructor(uint48 _K, uint24 _maxFee, uint256 _cooldownWindow) {
        K = _K;
        maxFee = _maxFee;
        cooldownWindow = _cooldownWindow;
    }

    /// @notice Place a bid for manager rights on `key`'s pool. If it wins, it becomes active
    /// `K` blocks from now. Deposit is pulled in key.currency0 and must cover at least K blocks
    /// of rent. Outbids the current pending challenger (if any), who is refunded in full.
    function bid(PoolKey calldata key, uint128 rent, uint128 deposit, uint24 fee) external {
        if (fee > maxFee) revert FeeTooHigh();
        if (rent == 0) revert RentIsZero();
        if (deposit < uint256(rent) * K) revert DepositTooLow();
        if (deposit % rent != 0) revert DepositNotMultipleOfRent();
        if (Currency.unwrap(key.currency0) == address(0)) revert NativeCurrencyNotSupported();

        _unlock(abi.encode(Action.Bid, abi.encode(key, msg.sender, rent, deposit, fee)));
    }

    /// @notice The active manager may raise or lower the fee they charge, capped at maxFee.
    function setFee(PoolKey calldata key, uint24 newFee) external {
        if (newFee > maxFee) revert FeeTooHigh();
        _unlock(abi.encode(Action.SetFee, abi.encode(key, msg.sender, newFee)));
    }

    /// @notice The active manager may top up their deposit to extend their runway.
    function topUpDeposit(PoolKey calldata key, uint128 amount) external {
        _unlock(abi.encode(Action.TopUp, abi.encode(key, msg.sender, amount)));
    }

    /// @notice The active manager may withdraw deposit down to the K-block minimum.
    function withdrawExcessDeposit(PoolKey calldata key, uint128 amount) external {
        _unlock(abi.encode(Action.Withdraw, abi.encode(key, msg.sender, amount)));
    }

    /// @notice Permissionless: accrues rent and processes a pending activation. Anyone may call
    /// this to keep the auction current even without a swap; the hook also calls it on every
    /// swap so state is always fresh at the point fees are applied.
    function pokeAuction(PoolKey calldata key) external {
        _unlock(abi.encode(Action.Poke, abi.encode(key)));
    }

    /// @notice The minimum rent a new bid must post right now to be accepted, reflecting any
    /// currently-applicable rent-velocity escalation. Note this reads state as of the last
    /// processed update; call `pokeAuction` first if a pending activation may be stale.
    function minRequiredRent(PoolKey calldata key) external view returns (uint256) {
        return _minRequiredRent(key.toId());
    }

    /// @dev Entry point for the concrete hook's `unlockCallback`, called by the PoolManager once
    /// `_unlock` has opened a session. Decodes and dispatches to the actual state-changing logic,
    /// which can now safely call `_donate` (and therefore `poolManager.donate/sync/settle`).
    /// @dev `sender` throughout this dispatch (and the `_do*` functions it calls) is the
    /// original external caller's msg.sender, captured and encoded at the top-level bid/setFee/
    /// topUp/withdraw entry point before `_unlock` was ever invoked. It cannot be spoofed:
    /// `data` here is exactly what we ourselves passed to `poolManager.unlock`, and PoolManager
    /// only ever echoes that back to `unlockCallback`, so no third party can substitute a
    /// different `sender` into `transferFrom`'s `from` argument in `_doBid`/`_doTopUp`.
    function _onUnlock(bytes calldata data) internal returns (bytes memory) {
        (Action action, bytes memory payload) = abi.decode(data, (Action, bytes));

        if (action == Action.Bid) {
            (PoolKey memory key, address sender, uint128 rent, uint128 deposit, uint24 fee) =
                abi.decode(payload, (PoolKey, address, uint128, uint128, uint24));
            _doBid(key, sender, rent, deposit, fee);
        } else if (action == Action.SetFee) {
            (PoolKey memory key, address sender, uint24 newFee) = abi.decode(payload, (PoolKey, address, uint24));
            _doSetFee(key, sender, newFee);
        } else if (action == Action.TopUp) {
            (PoolKey memory key, address sender, uint128 amount) = abi.decode(payload, (PoolKey, address, uint128));
            _doTopUp(key, sender, amount);
        } else if (action == Action.Withdraw) {
            (PoolKey memory key, address sender, uint128 amount) = abi.decode(payload, (PoolKey, address, uint128));
            _doWithdraw(key, sender, amount);
        } else {
            PoolKey memory key = abi.decode(payload, (PoolKey));
            _updateAuction(key, key.toId());
        }
        return bytes("");
    }

    function _doBid(PoolKey memory key, address sender, uint128 rent, uint128 deposit, uint24 fee) internal {
        PoolId poolId = key.toId();
        _updateAuction(key, poolId);

        uint256 requiredRent = _minRequiredRent(poolId);
        if (rent < requiredRent) revert BidTooLow();

        // effects before interactions: state reflects the new bid before either transfer fires,
        // even though PoolManager's own lock already rules out a reentrant path back in here
        Bid memory outgoingChallenger = nextBid[poolId];
        nextBid[poolId] = Bid({manager: sender, rent: rent, deposit: deposit, fee: fee});
        nextActivationBlock[poolId] = uint48(block.number) + K;
        emit Bid_(poolId, sender, rent, deposit, fee);

        if (outgoingChallenger.manager != address(0)) {
            // refund the outgoing challenger in full
            IERC20(Currency.unwrap(key.currency0)).safeTransfer(outgoingChallenger.manager, outgoingChallenger.deposit);
        }
        IERC20(Currency.unwrap(key.currency0)).safeTransferFrom(sender, address(this), deposit);
    }

    function _doSetFee(PoolKey memory key, address sender, uint24 newFee) internal {
        PoolId poolId = key.toId();
        _updateAuction(key, poolId);
        if (sender != topBid[poolId].manager) revert NotManager();
        topBid[poolId].fee = newFee;
        emit FeeUpdated(poolId, newFee);
    }

    function _doTopUp(PoolKey memory key, address sender, uint128 amount) internal {
        PoolId poolId = key.toId();
        _updateAuction(key, poolId);
        if (sender != topBid[poolId].manager) revert NotManager();
        topBid[poolId].deposit += amount;
        IERC20(Currency.unwrap(key.currency0)).safeTransferFrom(sender, address(this), amount);
    }

    function _doWithdraw(PoolKey memory key, address sender, uint128 amount) internal {
        PoolId poolId = key.toId();
        _updateAuction(key, poolId);
        Bid storage top = topBid[poolId];
        if (sender != top.manager) revert NotManager();
        uint256 minDeposit = uint256(top.rent) * K;
        if (uint256(top.deposit) - amount < minDeposit) revert WithdrawalBelowMinDeposit();
        top.deposit -= amount;
        IERC20(Currency.unwrap(key.currency0)).safeTransfer(sender, amount);
    }

    /// @dev Accrues rent owed since the last checkpoint (donating it to LPs), expires the
    /// manager if their deposit has run out, and activates a pending challenger once K blocks
    /// have elapsed since their winning bid. Safe to call either from within a swap (already
    /// inside an unlock session) or from `_onUnlock` (which opened its own).
    function _updateAuction(PoolKey memory key, PoolId poolId) internal {
        Bid storage top = topBid[poolId];
        uint48 last = lastAccrualBlock[poolId];

        if (top.manager != address(0) && block.number > last) {
            uint256 elapsed = block.number - last;
            uint256 rentDue = elapsed * top.rent;

            uint256 donationDue = 0;
            bool expired = false;
            address expiredManager = address(0);

            if (rentDue >= top.deposit) {
                // manager's runway ran out: clear the seat, then donate whatever remains
                donationDue = top.deposit;
                expired = true;
                expiredManager = top.manager;
                delete topBid[poolId];
            } else {
                // casting to uint128 is safe: this branch is rentDue < top.deposit, and
                // top.deposit is itself a uint128
                // forge-lint: disable-next-line(unsafe-typecast)
                top.deposit -= uint128(rentDue);
                donationDue = rentDue;
            }

            // interaction last: state above already reflects the accrual/expiry either way
            if (donationDue > 0) {
                _donate(key, donationDue);
                emit RentAccrued(poolId, donationDue);
            }
            if (expired) emit ManagerExpired(poolId, expiredManager);
        }
        lastAccrualBlock[poolId] = uint48(block.number);

        Bid memory challenger = nextBid[poolId];
        if (challenger.manager != address(0) && block.number >= nextActivationBlock[poolId]) {
            address oldManager = topBid[poolId].manager;
            uint128 leftover = topBid[poolId].deposit;

            uint48 sinceLastUsurp = uint48(block.number) - lastUsurpBlock[poolId];
            if (lastUsurpBlock[poolId] != 0 && sinceLastUsurp <= cooldownWindow) {
                recentUsurpCount[poolId] += 1;
            } else {
                recentUsurpCount[poolId] = 0;
            }
            lastUsurpBlock[poolId] = uint48(block.number);

            topBid[poolId] = challenger;
            delete nextBid[poolId];
            lastAccrualBlock[poolId] = uint48(block.number);

            emit Usurped(poolId, oldManager, challenger.manager, recentUsurpCount[poolId]);

            // interaction last: the outgoing manager's leftover deposit, refunded only after
            // every state write above has already landed
            if (leftover > 0 && oldManager != address(0)) {
                IERC20(Currency.unwrap(key.currency0)).safeTransfer(oldManager, leftover);
            }
        }
    }

    /// @dev The minimum rent a new challenger must post to be accepted as `nextBid`. Base
    /// increment is MIN_INCREMENT_BPS over the current top bid (or over the current challenger,
    /// if higher). The rent-velocity throttle adds ESCALATION_BPS_PER_REPEAT of that base
    /// increment for every recent rapid usurpation on this pool, regardless of who is bidding.
    function _minRequiredRent(PoolId poolId) internal view returns (uint256) {
        uint256 floor = topBid[poolId].rent;
        uint256 challengerRent = nextBid[poolId].rent;
        if (challengerRent > floor) floor = challengerRent;

        // slither: floor and baseIncrement are compared to 0 only to apply a "round up to a
        // nominal minimum of 1" floor on our own derived arithmetic, not as a security gate on
        // an externally-influenced balance — the strict equality here is intentional and safe.
        if (floor == 0) return 1; // no active manager or challenger: any positive rent qualifies

        uint256 baseIncrement = (floor * MIN_INCREMENT_BPS) / 10_000;
        if (baseIncrement == 0) baseIncrement = 1;

        // escalation is derived from `floor` directly rather than from the already-rounded
        // `baseIncrement`, and divided once at the end, so its own rounding doesn't compound on
        // top of baseIncrement's.
        uint256 escalation = (floor * MIN_INCREMENT_BPS * ESCALATION_BPS_PER_REPEAT * recentUsurpCount[poolId]) / 1e8;
        return floor + baseIncrement + escalation;
    }

    /// @dev Opens a PoolManager unlock session for a fresh top-level call. The concrete hook
    /// implements this as `poolManager.unlock(data)`.
    function _unlock(bytes memory data) internal virtual returns (bytes memory);

    function _donate(PoolKey memory key, uint256 amount) internal virtual;
}
