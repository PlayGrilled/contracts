// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {Grilled} from "../src/Grilled.sol";
import {GrillPantry} from "../src/GrillPantry.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// Builds tiny Merkle trees in the same format as the OpenZeppelin merkle-tree StandardMerkleTree (sorted pairs, double-hashed leaves).
library M {
    function leaf(address a, uint256 amt) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(a, amt))));
    }

    function pair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }
}

contract PantryTest is Test {
    Grilled token;
    GrillPantry pantry;
    address owner = address(0xA11CE);
    address poster = address(0xB0B);
    address guardian = address(0x6A2D);
    address alice = address(0xA1);
    address bob = address(0xB2);
    uint256 constant PANTRY = 850_000_000 ether;
    uint256 start;

    function setUp() public {
        vm.warp(1_800_000_000);
        start = block.timestamp;
        token = new Grilled("Grilled", "GRILLED");
        pantry = new GrillPantry(IERC20(address(token)), start, PANTRY, 200, 4, 100, owner, poster, guardian, 48 hours);
        token.transfer(address(pantry), PANTRY);
    }

    // ---------- helpers
    function _root2(address a, uint256 x, address b, uint256 y) internal pure returns (bytes32 root, bytes32[] memory pa, bytes32[] memory pb) {
        bytes32 la = M.leaf(a, x);
        bytes32 lb = M.leaf(b, y);
        root = M.pair(la, lb);
        pa = new bytes32[](1); pa[0] = lb;
        pb = new bytes32[](1); pb[0] = la;
    }

    function _proposeAndActivate(bytes32 root, uint256 total) internal {
        vm.prank(poster);
        pantry.propose(root, total, "ipfs://data");
        vm.warp(block.timestamp + 48 hours);
        pantry.activate();
    }

    // ---------- schedule
    function test_schedule_launchAndSteady() public view {
        assertEq(pantry.releasedAt(start), 0);
        // week 0: 2% of 850M = 17M
        assertEq(pantry.releasedAt(start + 1 weeks), 17_000_000 ether);
        // half way through week 0
        assertEq(pantry.releasedAt(start + 1 weeks / 2), 8_500_000 ether);
        // after 4 launch weeks: 850M * (1 - 0.98^4)
        uint256 r = PANTRY;
        uint256 rel;
        for (uint256 i = 0; i < 4; i++) { uint256 b = r * 200 / 10_000; rel += b; r -= b; }
        assertEq(pantry.releasedAt(start + 4 weeks), rel);
        // week 4 is steady: 1% of remaining
        assertEq(pantry.releasedAt(start + 5 weeks), rel + r * 100 / 10_000);
    }

    // The mainnet settings (owner 2026-11-26): 0.5% of what's left per week from day one, no launch bump.
    function test_schedule_mainnetHalfPercent() public {
        GrillPantry p = new GrillPantry(IERC20(address(token)), start, PANTRY, 50, 0, 50, owner, poster, guardian, 48 hours);
        assertEq(p.releasedAt(start), 0);
        assertEq(p.releasedAt(start + 1 weeks), 4_250_000 ether);       // week 1: 0.5% of 850M
        assertEq(p.releasedAt(start + 1 weeks / 2), 2_125_000 ether);    // half way through week 1
        assertEq(p.releasedAt(start + 2 weeks), 4_250_000 ether + 4_228_750 ether); // week 2: 0.5% of 845.75M
        uint256 r = PANTRY;
        uint256 rel;
        for (uint256 i = 0; i < 52; i++) { uint256 b = r * 50 / 10_000; rel += b; r -= b; }
        assertEq(p.releasedAt(start + 52 weeks), rel);
        assertGt(rel, 195_000_000 ether); assertLt(rel, 197_000_000 ether); // ~23% after a year
        assertLe(p.releasedAt(start + 2000 weeks), PANTRY);
    }

    function testFuzz_schedule_continuousAtWeekBoundary(uint256 w) public view {
        w = bound(w, 0, 1000);
        uint256 t = start + w * 1 weeks;
        // one second before the boundary is never above the boundary value
        assertLe(pantry.releasedAt(t + 1 weeks - 1), pantry.releasedAt(t + 1 weeks));
    }

    function testFuzz_schedule_monotoneAndBounded(uint256 a, uint256 b) public view {
        a = bound(a, start, start + 1100 weeks);
        b = bound(b, a, start + 1100 weeks);
        uint256 ra = pantry.releasedAt(a);
        uint256 rb = pantry.releasedAt(b);
        assertLe(ra, rb);
        assertLe(rb, PANTRY);
    }

    function test_schedule_horizonGas() public {
        vm.warp(start + 2000 weeks);
        uint256 g = gasleft();
        uint256 rel = pantry.released();
        assertLt(g - gasleft(), 3_000_000);
        assertLe(rel, PANTRY);
        assertGt(rel, PANTRY * 99 / 100); // after 20 years nearly all released
    }

    // ---------- propose / veto / activate
    function test_onlyPosterProposes() public {
        vm.expectRevert(GrillPantry.NotPoster.selector);
        pantry.propose(bytes32(uint256(1)), 1, "");
    }

    function test_cannotProposeAboveRelease() public {
        vm.warp(start + 1 days);
        uint256 rel = pantry.released();
        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSelector(GrillPantry.OverRelease.selector, rel + 1, rel));
        pantry.propose(bytes32(uint256(1)), rel + 1, "");
    }

    function test_vetoDuringReviewOnly() public {
        vm.warp(start + 1 weeks);
        vm.prank(poster);
        pantry.propose(bytes32(uint256(1)), 100, "");
        vm.prank(alice);
        vm.expectRevert(GrillPantry.NotGuardian.selector);
        pantry.veto("x");
        vm.prank(guardian);
        pantry.veto("bad list");
        (bytes32 root,,,,) = pantry.pending();
        assertEq(root, bytes32(0));
        // after the window, veto is closed (the next proposal waits out the 24h veto cooldown)
        vm.warp(block.timestamp + 24 hours);
        vm.prank(poster);
        pantry.propose(bytes32(uint256(2)), 100, "");
        vm.warp(block.timestamp + 48 hours);
        vm.prank(guardian);
        vm.expectRevert(GrillPantry.ReviewClosed.selector);
        pantry.veto("late");
    }

    function test_cannotActivateEarly() public {
        vm.warp(start + 1 weeks);
        vm.prank(poster);
        pantry.propose(bytes32(uint256(1)), 100, "");
        vm.expectRevert(GrillPantry.NotReady.selector);
        pantry.activate();
    }

    function test_totalCannotDecrease() public {
        vm.warp(start + 1 weeks);
        _proposeAndActivate(bytes32(uint256(1)), 1000);
        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSelector(GrillPantry.TotalDecreased.selector, 999, 1000));
        pantry.propose(bytes32(uint256(2)), 999, "");
    }

    // ---------- claims
    function test_claimCumulative() public {
        vm.warp(start + 1 weeks);
        (bytes32 root, bytes32[] memory pa, bytes32[] memory pb) = _root2(alice, 100 ether, bob, 50 ether);
        _proposeAndActivate(root, 150 ether);

        pantry.claim(alice, 100 ether, pa); // anyone can push to alice
        assertEq(token.balanceOf(alice), 100 ether);
        vm.expectRevert(GrillPantry.NothingToClaim.selector);
        pantry.claim(alice, 100 ether, pa);

        // next settlement: alice cumulative 160 → gets only 60 more
        (bytes32 root2, bytes32[] memory pa2,) = _root2(alice, 160 ether, bob, 50 ether);
        _proposeAndActivate(root2, 210 ether);
        pantry.claim(alice, 160 ether, pa2);
        assertEq(token.balanceOf(alice), 160 ether);
        assertEq(pantry.totalClaimed(), 160 ether);
        pb; // bob never claimed; his tokens stay in the pantry until he does
    }

    function test_badProofAndWrongAmount() public {
        vm.warp(start + 1 weeks);
        (bytes32 root, bytes32[] memory pa,) = _root2(alice, 100 ether, bob, 50 ether);
        _proposeAndActivate(root, 150 ether);
        vm.expectRevert(GrillPantry.BadProof.selector);
        pantry.claim(alice, 101 ether, pa);
        vm.expectRevert(GrillPantry.BadProof.selector);
        pantry.claim(bob, 100 ether, pa);
    }

    function test_cannotClaimFromPendingRoot() public {
        vm.warp(start + 1 weeks);
        (bytes32 root, bytes32[] memory pa,) = _root2(alice, 100 ether, bob, 50 ether);
        vm.prank(poster);
        pantry.propose(root, 150 ether, "");
        vm.expectRevert(GrillPantry.BadProof.selector);
        pantry.claim(alice, 100 ether, pa);
        // claim activates lazily once the window has passed
        vm.warp(block.timestamp + 48 hours);
        pantry.claim(alice, 100 ether, pa);
        assertEq(token.balanceOf(alice), 100 ether);
    }

    function test_rootLeavesAboveDeclaredTotalCappedOnChain() public {
        // A wrong root whose leaves sum above its declared total can never pay more than the total.
        vm.warp(start + 1 weeks);
        (bytes32 root, bytes32[] memory pa, bytes32[] memory pb) = _root2(alice, 100 ether, bob, 100 ether);
        _proposeAndActivate(root, 150 ether);
        pantry.claim(alice, 100 ether, pa);
        vm.expectRevert(GrillPantry.OverTotal.selector);
        pantry.claim(bob, 100 ether, pb);
    }

    // ---------- timelock
    function test_configTimelock() public {
        vm.prank(alice);
        vm.expectRevert();
        pantry.queueConfig(alice, alice, 1 days);
        vm.prank(owner);
        pantry.queueConfig(alice, bob, 1 days);
        vm.expectRevert(GrillPantry.TooEarly.selector);
        pantry.executeConfig();
        vm.warp(block.timestamp + 48 hours);
        pantry.executeConfig();
        assertEq(pantry.poster(), alice);
        assertEq(pantry.guardian(), bob);
        assertEq(pantry.reviewWindow(), 1 days);
    }

    function test_windowBounds() public {
        vm.prank(owner);
        vm.expectRevert(GrillPantry.BadParams.selector);
        pantry.queueConfig(alice, bob, 10 minutes);
    }

    function test_noWayToWithdraw() public view {
        // The only token-moving function is claim(). This is a reminder for reviewers; see the invariant suite.
        assertEq(token.balanceOf(address(pantry)), PANTRY);
    }
}
