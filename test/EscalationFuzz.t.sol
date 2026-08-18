// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {PoolId} from "v4-core/types/PoolId.sol";
import {AmAmmAuctionHarness} from "./harness/AmAmmAuctionHarness.sol";

/// @notice Fuzzes the rent-velocity escalation formula (_minRequiredRent) in isolation from the
/// PoolManager/hook machinery — this is the pure math at the center of Turnstile's contribution,
/// so it gets exercised across the full realistic input space, not just the handful of examples
/// in TurnstileHook.t.sol.
contract EscalationFuzzTest is Test {
    AmAmmAuctionHarness harness;
    PoolId constant POOL = PoolId.wrap(bytes32(uint256(1)));

    uint48 constant K = 10;
    uint24 constant MAX_FEE = 100_000;
    uint256 constant COOLDOWN = 20;

    function setUp() public {
        harness = new AmAmmAuctionHarness(K, MAX_FEE, COOLDOWN);
    }

    /// @dev The required rent never falls below the current floor (top bid, or the pending
    /// challenger's rent if that's higher) — across the entire uint128 rent range and the
    /// entire uint32 usurp-count range, no reverts, no silent truncation.
    function testFuzz_neverBelowFloor(uint128 topRent, uint128 nextRent, uint32 usurpCount) public {
        harness.setTopBidRent(POOL, topRent);
        harness.setNextBidRent(POOL, nextRent);
        harness.setRecentUsurpCount(POOL, usurpCount);

        uint256 floor = topRent > nextRent ? topRent : nextRent;
        uint256 required = harness.minRequiredRentOf(POOL);

        assertGe(required, floor, "required rent must never be below the current floor");
    }

    /// @dev With no active manager and no pending challenger, any positive rent qualifies —
    /// the escalation throttle shouldn't gate entry to an empty auction.
    function testFuzz_emptyAuction_anyPositiveRentQualifies(uint32 usurpCount) public {
        harness.setRecentUsurpCount(POOL, usurpCount); // stale counter shouldn't matter here
        uint256 required = harness.minRequiredRentOf(POOL);
        assertEq(required, 1, "an empty auction should require only a nominal positive rent");
    }

    /// @dev The core property: escalation is monotonically non-decreasing in recentUsurpCount.
    /// A higher repeat-usurpation count must never make bidding *cheaper* — if it did, the
    /// throttle would be pointless.
    function testFuzz_monotonicInUsurpCount(uint128 topRent, uint32 countA, uint32 countB) public {
        vm.assume(topRent > 0);
        (uint32 lo, uint32 hi) = countA <= countB ? (countA, countB) : (countB, countA);

        harness.setTopBidRent(POOL, topRent);

        harness.setRecentUsurpCount(POOL, lo);
        uint256 requiredLo = harness.minRequiredRentOf(POOL);

        harness.setRecentUsurpCount(POOL, hi);
        uint256 requiredHi = harness.minRequiredRentOf(POOL);

        assertGe(requiredHi, requiredLo, "escalation must not decrease as repeat usurpations increase");
    }

    /// @dev With zero prior usurpations, the required rent is exactly the base +10% increment
    /// (or the nominal minimum of 1, if the floor itself rounds to 0) — no escalation applied.
    function testFuzz_zeroUsurpCount_isExactlyBaseIncrement(uint128 topRent) public {
        vm.assume(topRent > 0);
        harness.setTopBidRent(POOL, topRent);
        harness.setRecentUsurpCount(POOL, 0);

        uint256 baseIncrement = (uint256(topRent) * harness.MIN_INCREMENT_BPS()) / 10_000;
        if (baseIncrement == 0) baseIncrement = 1;

        assertEq(harness.minRequiredRentOf(POOL), uint256(topRent) + baseIncrement);
    }

    /// @dev The challenger's rent, not just the active manager's, sets the floor — you can't
    /// undercut a pending higher bid by targeting the (lower) active manager's rent instead.
    function testFuzz_challengerRentSetsFloorWhenHigher(uint128 topRent, uint128 nextRent) public {
        vm.assume(nextRent > topRent);
        harness.setTopBidRent(POOL, topRent);
        harness.setNextBidRent(POOL, nextRent);
        harness.setRecentUsurpCount(POOL, 0);

        uint256 baseIncrement = (uint256(nextRent) * harness.MIN_INCREMENT_BPS()) / 10_000;
        if (baseIncrement == 0) baseIncrement = 1;

        assertEq(harness.minRequiredRentOf(POOL), uint256(nextRent) + baseIncrement);
    }
}
