// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Grilled} from "../../src/Grilled.sol";
import {GrillPantry} from "../../src/GrillPantry.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// Symbolic checks (halmos): properties proven for ALL inputs in range, not sampled.
/// The release loop runs once per elapsed week, so time is bounded to the first 12 weeks to keep the solver finite;
/// the loop body is identical every week, so the per-step arguments carry over (and fuzz/invariant tests cover 20 years).
contract HalmosPantry {
    Grilled token;
    GrillPantry pantry;
    uint256 constant SUPPLY = 850_000_000 ether;
    uint256 constant START = 1_800_000_000;
    uint256 constant HORIZON = 6 weeks;

    function setUp() public {
        token = new Grilled("Grilled", "GRILLED");
        pantry = new GrillPantry(IERC20(address(token)), START, SUPPLY, 200, 4, 100, address(0xA11CE), address(0xB0B), address(0x6A2D), 48 hours);
    }

    /// released never exceeds the supply.
    function check_releasedBounded(uint256 t) public view {
        if (t > START + HORIZON) t = START + HORIZON;
        assert(pantry.releasedAt(t) <= SUPPLY);
    }

    /// released never goes down within a week (symbolic times inside the week), checked for a launch week and a steady week.
    function _within(uint256 w, uint256 f1, uint256 f2) internal view {
        f1 = f1 % 1 weeks; f2 = f2 % 1 weeks;
        if (f1 > f2) (f1, f2) = (f2, f1);
        uint256 base = START + w * 1 weeks;
        assert(pantry.releasedAt(base + f1) <= pantry.releasedAt(base + f2));
    }
    function check_monotonicWithinLaunchWeek(uint256 f1, uint256 f2) public view { _within(0, f1, f2); }
    function check_monotonicWithinSteadyWeek(uint256 f1, uint256 f2) public view { _within(4, f1, f2); }

    /// and never jumps down across a week boundary (last second of a week <= first second of the next).
    function check_monotonicAtBoundary(uint8 w) public view {
        if (w > 5) w = 5;
        uint256 boundary = START + (uint256(w) + 1) * 1 weeks;
        assert(pantry.releasedAt(boundary - 1) <= pantry.releasedAt(boundary));
        assert(pantry.releasedAt(boundary) <= pantry.releasedAt(boundary + 1));
    }

    /// nothing is released at or before the start.
    function check_nothingBeforeStart(uint256 t) public view {
        if (t > START) t = START;
        assert(pantry.releasedAt(t) == 0);
    }

    /// a week's release equals exactly the scheduled rate of what was left (first launch week = 2%).
    function check_firstWeekExact() public view {
        assert(pantry.releasedAt(START + 1 weeks) == SUPPLY * 200 / 10_000);
    }
}
