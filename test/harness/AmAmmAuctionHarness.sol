// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {AmAmmAuction} from "../../src/AmAmmAuction.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {PoolId} from "v4-core/types/PoolId.sol";

/// @notice Exposes AmAmmAuction's internals for direct, fast unit/fuzz testing of the pure
/// escalation math, decoupled from PoolManager/hook plumbing. Not used in the real deployment.
contract AmAmmAuctionHarness is AmAmmAuction {
    constructor(uint48 _K, uint24 _maxFee, uint256 _cooldownWindow) AmAmmAuction(_K, _maxFee, _cooldownWindow) {}

    function _donate(PoolKey memory, uint256) internal override {}

    // Not exercised by the fuzz tests this harness exists for: they arrange state directly via
    // the setters below rather than driving it through the real bid lifecycle.
    function _unlock(bytes memory) internal pure override returns (bytes memory) {
        return bytes("");
    }

    function setTopBidRent(PoolId poolId, uint128 rent) external {
        topBid[poolId].rent = rent;
    }

    function setNextBidRent(PoolId poolId, uint128 rent) external {
        nextBid[poolId].rent = rent;
    }

    function setRecentUsurpCount(PoolId poolId, uint32 count) external {
        recentUsurpCount[poolId] = count;
    }

    function minRequiredRentOf(PoolId poolId) external view returns (uint256) {
        return _minRequiredRent(poolId);
    }
}
