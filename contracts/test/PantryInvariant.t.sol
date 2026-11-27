// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {Grilled} from "../src/Grilled.sol";
import {GrillPantry} from "../src/GrillPantry.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// Random sequences of time passing, proposals (honest and greedy), vetoes, activations and claims.
contract Handler is Test {
    GrillPantry public pantry;
    address poster;
    address guardian;
    address[3] public users = [address(0x1001), address(0x1002), address(0x1003)];
    uint256[3] public cum; // cumulative earnings in the current active root
    uint256[3] public pend; // in the pending root
    bytes32 pendingRoot;
    uint256 public claims; // successful claims, to prove the run did real work
    uint256 public proposals;
    uint256 public vetoes;

    constructor(GrillPantry p, address poster_, address guardian_) {
        pantry = p;
        poster = poster_;
        guardian = guardian_;
    }

    function _leaf(address a, uint256 x) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(a, x))));
    }

    function _hash(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    // 3 leaves: root = H(H(l0,l1), l2)
    function _root(uint256[3] memory v) internal view returns (bytes32) {
        return _hash(_hash(_leaf(users[0], v[0]), _leaf(users[1], v[1])), _leaf(users[2], v[2]));
    }

    function _proof(uint256 i, uint256[3] memory v) internal view returns (bytes32[] memory p) {
        bytes32 l0 = _leaf(users[0], v[0]);
        bytes32 l1 = _leaf(users[1], v[1]);
        bytes32 l2 = _leaf(users[2], v[2]);
        if (i == 2) { p = new bytes32[](1); p[0] = _hash(l0, l1); }
        else { p = new bytes32[](2); p[0] = i == 0 ? l1 : l0; p[1] = l2; }
    }

    function warp(uint256 dt) external {
        vm.warp(block.timestamp + bound(dt, 1 hours, 3 weeks));
    }

    function propose(uint256 a, uint256 b, uint256 c, bool greedy) external {
        uint256 rel = pantry.released();
        (,uint256 activeTotal,,,) = pantry.active();
        uint256[3] memory v;
        uint256[3] memory add = [bound(a, 0, 1e24), bound(b, 0, 1e24), bound(c, 0, 1e24)];
        for (uint256 i; i < 3; i++) v[i] = cum[i] + add[i];
        uint256 sum = v[0] + v[1] + v[2];
        // greedy: declare a smaller total than the leaves add up to (a buggy server); the contract must still cap payouts
        uint256 total = greedy ? sum / 2 : sum;
        if (total < activeTotal) total = activeTotal;
        if (total > rel) return;
        vm.prank(poster);
        pantry.propose(_root(v), total, "");
        pend = v;
        proposals++;
        pendingRoot = _root(v);
    }

    function veto() external {
        (bytes32 r,, uint64 readyAt,,) = pantry.pending();
        if (r == bytes32(0) || block.timestamp >= readyAt) return;
        vm.prank(guardian);
        pantry.veto("test");
        vetoes++;
        pendingRoot = bytes32(0);
    }

    function claim(uint256 who) external {
        uint256 i = bound(who, 0, 2);
        // activation may happen inside claim; mirror it
        (bytes32 r,, uint64 readyAt,,) = pantry.pending();
        if (r != bytes32(0) && block.timestamp >= readyAt && r == pendingRoot) { cum = pend; pendingRoot = bytes32(0); }
        (bytes32 ar,,,,) = pantry.active();
        if (ar == bytes32(0)) return;
        try pantry.claim(users[i], cum[i], _proof(i, cum)) { claims++; } catch {}
    }
}

contract PantryInvariant is Test {
    Grilled token;
    GrillPantry pantry;
    Handler handler;
    uint256 constant PANTRY = 850_000_000 ether;

    function setUp() public {
        vm.warp(1_800_000_000);
        token = new Grilled("Grilled", "GRILLED");
        address poster = address(0xB0B);
        address guardian = address(0x6A2D);
        pantry = new GrillPantry(IERC20(address(token)), block.timestamp, PANTRY, 200, 4, 100, address(0xA11CE), poster, guardian, 48 hours);
        token.transfer(address(pantry), PANTRY);
        handler = new Handler(pantry, poster, guardian);
        targetContract(address(handler));
    }

    function afterInvariant() public view {
        // Across a run the handler should have proposed and claimed at least sometimes.
        assertGt(handler.proposals() + handler.claims() + handler.vetoes(), 0);
    }

    /// Never pays out more than the schedule has released.
    function invariant_claimsWithinRelease() public view {
        assertLe(pantry.totalClaimed(), pantry.released());
    }

    /// Never pays out more than the active root's declared total.
    function invariant_claimsWithinActiveTotal() public view {
        (, uint256 total,,,) = pantry.active();
        assertLe(pantry.totalClaimed(), total);
    }

    /// Tokens only ever leave through claims: pantry balance + claimed == funded amount.
    function invariant_conservation() public view {
        assertEq(token.balanceOf(address(pantry)) + pantry.totalClaimed(), PANTRY);
    }

    /// Each user received exactly what the contract recorded as claimed for them.
    function invariant_perUserAccounting() public view {
        for (uint256 i; i < 3; i++) {
            address u = handler.users(i);
            assertEq(token.balanceOf(u), pantry.claimed(u));
        }
    }
}

contract PantryActivity is Test {
    // Sanity: one long deterministic sequence through the handler yields real claims.
    function test_handlerDoesRealWork() public {
        vm.warp(1_800_000_000);
        Grilled token = new Grilled("Grilled", "GRILLED");
        GrillPantry pantry = new GrillPantry(IERC20(address(token)), block.timestamp, 850_000_000 ether, 200, 4, 100, address(0xA11CE), address(0xB0B), address(0x6A2D), 48 hours);
        token.transfer(address(pantry), 850_000_000 ether);
        Handler h = new Handler(pantry, address(0xB0B), address(0x6A2D));
        for (uint256 k; k < 30; k++) {
            h.warp(3 days);
            h.propose(k * 1e21 + 1, k * 7e20, k * 3e20, k % 5 == 0);
            h.warp(3 days);
            h.claim(k);
            h.claim(k + 1);
        }
        assertGt(h.claims(), 10);
        assertGt(pantry.totalClaimed(), 0);
        assertEq(token.balanceOf(address(pantry)) + pantry.totalClaimed(), 850_000_000 ether);
    }
}
