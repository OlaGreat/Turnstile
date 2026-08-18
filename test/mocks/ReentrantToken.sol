// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

/// @notice An ERC20 whose `transfer` can be armed to make one arbitrary call before completing,
/// simulating a token with transfer hooks (e.g. ERC777-style) reentering the caller. Used to
/// prove Turnstile's accounting can't be corrupted by a malicious/unusual currency0.
contract ReentrantToken is MockERC20 {
    address public reentryTarget;
    bytes public reentryCalldata;
    bool public armed;

    constructor() MockERC20("Reentrant", "RENT", 18) {}

    function setReentry(address target, bytes calldata data) external {
        reentryTarget = target;
        reentryCalldata = data;
        armed = true;
    }

    function transfer(address to, uint256 amount) public override returns (bool) {
        _maybeReenter();
        return super.transfer(to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        _maybeReenter();
        return super.transferFrom(from, to, amount);
    }

    function _maybeReenter() internal {
        if (armed) {
            armed = false; // disarm first: this call must not recurse forever
            (bool ok, bytes memory returndata) = reentryTarget.call(reentryCalldata);
            if (!ok) {
                assembly {
                    revert(add(returndata, 32), mload(returndata))
                }
            }
        }
    }
}
