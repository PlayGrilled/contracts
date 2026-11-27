// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {VestingWallet} from "@openzeppelin/contracts/finance/VestingWallet.sol";
import {VestingWalletCliff} from "@openzeppelin/contracts/finance/VestingWalletCliff.sol";

/// @title TeamVesting
/// @notice The team's 5% of $GRILLED: nothing before the cliff, then linear from `start` to `start + duration`
///         (at the cliff, everything accrued since `start` unlocks at once). OpenZeppelin VestingWallet + VestingWalletCliff.
///         Launch settings: start = launch, duration = 365 days, cliff = 90 days, beneficiary = the Treasury Safe.
contract TeamVesting is VestingWalletCliff {
    error NoRenounce();

    constructor(address beneficiary, uint64 start, uint64 duration, uint64 cliffSeconds)
        VestingWallet(beneficiary, start, duration)
        VestingWalletCliff(cliffSeconds)
    {}

    /// @notice Renouncing would leave the vested tokens with nowhere to go (release pays the owner), so it's disabled.
    function renounceOwnership() public pure override {
        revert NoRenounce();
    }
}
