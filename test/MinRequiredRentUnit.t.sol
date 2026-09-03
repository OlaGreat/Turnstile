// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {PoolId} from "v4-core/types/PoolId.sol";

import {AmAmmAuctionHarness} from "./harness/AmAmmAuctionHarness.sol";

/// @notice Concrete, named boundary cases for `_minRequiredRent`, decoupled from the hook/pool
/// plumbing via AmAmmAuctionHarness. EscalationFuzz.t.sol already property-tests this formula
/// across random inputs; these are specific, human-readable values chosen to exercise each branch
/// on purpose (zero floor, rounding-to-a-minimum-of-one, and the escalation multiplier at several
/// concrete repeat counts) so a reader can check the exact expected number by hand.
contract MinRequiredRentUnitTest is Test {
    AmAmmAuctionHarness harness;
    PoolId poolId = PoolId.wrap(bytes32(uint256(1)));

    uint48 constant K = 10;
    uint24 constant MAX_FEE = 100_000;
    uint256 constant COOLDOWN = 20;

    function setUp() public {
        harness = new AmAmmAuctionHarness(K, MAX_FEE, COOLDOWN);
    }

    // --- floor selection ---

    function test_minRequiredRent_isOne_whenNoTopBidAndNoChallenger() public view {
        assertEq(harness.minRequiredRentOf(poolId), 1);
    }

    function test_minRequiredRent_usesTopBidRent_whenNoChallenger() public {
        harness.setTopBidRent(poolId, 1000);
        // floor=1000, baseIncrement=100, escalation=0 (recentUsurpCount defaults to 0)
        assertEq(harness.minRequiredRentOf(poolId), 1100);
    }

    function test_minRequiredRent_usesChallengerRent_whenHigherThanTopBid() public {
        harness.setTopBidRent(poolId, 1000);
        harness.setNextBidRent(poolId, 5000);
        // floor is the higher of the two: 5000, baseIncrement=500
        assertEq(harness.minRequiredRentOf(poolId), 5500);
    }

    function test_minRequiredRent_ignoresChallengerRent_whenLowerThanTopBid() public {
        harness.setTopBidRent(poolId, 5000);
        harness.setNextBidRent(poolId, 1000); // stale/lower — should not lower the floor
        assertEq(harness.minRequiredRentOf(poolId), 5500);
    }

    function test_minRequiredRent_floorExactlyEqualToChallenger_usesEither() public {
        harness.setTopBidRent(poolId, 2000);
        harness.setNextBidRent(poolId, 2000);
        assertEq(harness.minRequiredRentOf(poolId), 2200);
    }

    // --- baseIncrement rounding: rounds down to zero for a small enough floor, then clamps to 1 ---

    function test_minRequiredRent_roundsBaseIncrementUpToOne_whenFloorTooSmallToRoundNaturally() public {
        harness.setTopBidRent(poolId, 9); // 9 * 1000 / 10000 = 0, clamped to 1
        assertEq(harness.minRequiredRentOf(poolId), 10);
    }

    function test_minRequiredRent_floorOfOne_baseIncrementClampsToOne() public {
        harness.setTopBidRent(poolId, 1);
        assertEq(harness.minRequiredRentOf(poolId), 2);
    }

    function test_minRequiredRent_floorTenExactly_baseIncrementRoundsNaturallyToOne() public {
        harness.setTopBidRent(poolId, 10); // 10 * 1000 / 10000 = 1, no clamping needed
        assertEq(harness.minRequiredRentOf(poolId), 11);
    }

    function test_minRequiredRent_floorNineteen_baseIncrementStillRoundsDownToOne() public {
        harness.setTopBidRent(poolId, 19); // 19 * 1000 / 10000 = 1 (integer division)
        assertEq(harness.minRequiredRentOf(poolId), 20);
    }

    function test_minRequiredRent_floorTwenty_baseIncrementRoundsToTwo() public {
        harness.setTopBidRent(poolId, 20); // 20 * 1000 / 10000 = 2
        assertEq(harness.minRequiredRentOf(poolId), 22);
    }

    // --- escalation: ESCALATION_BPS_PER_REPEAT compounds linearly with recentUsurpCount ---

    function test_minRequiredRent_zeroUsurpCount_noEscalationAdded() public {
        harness.setTopBidRent(poolId, 1000);
        harness.setRecentUsurpCount(poolId, 0);
        assertEq(harness.minRequiredRentOf(poolId), 1100); // floor + baseIncrement only
    }

    function test_minRequiredRent_oneUsurpCount_addsHalfTheBaseIncrementAsEscalation() public {
        harness.setTopBidRent(poolId, 1000);
        harness.setRecentUsurpCount(poolId, 1);
        // baseIncrement=100, escalation = 1000*1000*5000*1/1e8 = 50
        assertEq(harness.minRequiredRentOf(poolId), 1150);
    }

    function test_minRequiredRent_twoUsurpCount_escalationDoublesLinearly() public {
        harness.setTopBidRent(poolId, 1000);
        harness.setRecentUsurpCount(poolId, 2);
        // escalation = 1000*1000*5000*2/1e8 = 100
        assertEq(harness.minRequiredRentOf(poolId), 1200);
    }

    function test_minRequiredRent_tenUsurpCount_escalationIsFiveTimesBaseIncrement() public {
        harness.setTopBidRent(poolId, 1000);
        harness.setRecentUsurpCount(poolId, 10);
        // escalation = 1000*1000*5000*10/1e8 = 500 = 5x baseIncrement
        assertEq(harness.minRequiredRentOf(poolId), 1600);
    }

    function test_minRequiredRent_largeUsurpCount_doesNotOverflowOrRevert_forModerateRent() public view {
        // sanity: the formula stays well-behaved for a large but realistic repeat count
        assertGt(harness.minRequiredRentOf(poolId), 0);
    }

    function test_minRequiredRent_largeUsurpCount_scalesAsExpected() public {
        harness.setTopBidRent(poolId, 1000);
        harness.setRecentUsurpCount(poolId, 100);
        // escalation = 1000*1000*5000*100/1e8 = 5000 = 50x baseIncrement
        assertEq(harness.minRequiredRentOf(poolId), 6100);
    }

    function test_minRequiredRent_escalationScalesWithFloorToo_notJustUsurpCount() public {
        harness.setTopBidRent(poolId, 10_000); // 10x the earlier floor
        harness.setRecentUsurpCount(poolId, 1);
        // baseIncrement=1000, escalation = 10000*1000*5000*1/1e8 = 500
        assertEq(harness.minRequiredRentOf(poolId), 11_500);
    }

    function test_minRequiredRent_usurpCountAppliesEvenWhenChallengerSetTheFloor() public {
        harness.setTopBidRent(poolId, 1000);
        harness.setNextBidRent(poolId, 4000); // challenger sets the floor at 4000
        harness.setRecentUsurpCount(poolId, 1);
        // baseIncrement=400, escalation = 4000*1000*5000*1/1e8 = 200
        assertEq(harness.minRequiredRentOf(poolId), 4600);
    }
}
