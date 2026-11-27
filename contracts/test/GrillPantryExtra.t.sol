// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {Grilled} from "../src/Grilled.sol";
import {GrillPantry} from "../src/GrillPantry.sol";
import {TeamVesting} from "../src/TeamVesting.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

library L {
    function leaf(address a, uint256 amt) internal pure returns (bytes32) { return keccak256(bytes.concat(keccak256(abi.encode(a, amt)))); }
    function pair(bytes32 a, bytes32 b) internal pure returns (bytes32) { return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a)); }
}

/// ERC20 that calls back into the Pantry on every transfer (ERC-777-style hook) to try to re-enter claim().
contract HookToken is ERC20 {
    GrillPantry public pantry;
    address public victim; uint256 public amt; bytes32[] public proof;
    bool public reentered; bool public reentrySucceeded;
    constructor() ERC20("Hook", "HOOK") { _mint(msg.sender, 1e30); }
    function arm(GrillPantry p, address v, uint256 a, bytes32[] calldata pr) external { pantry = p; victim = v; amt = a; proof = pr; }
    function _update(address from, address to, uint256 value) internal override {
        super._update(from, to, value);
        if (address(pantry) != address(0) && from == address(pantry) && !reentered) {
            reentered = true;
            try pantry.claim(victim, amt, proof) { reentrySucceeded = true; } catch {}
        }
    }
}

contract PantryExtraTest is Test {
    event Proposed(uint64 indexed epoch, bytes32 root, uint256 total, uint64 readyAt, string dataURI);
    event Vetoed(uint64 indexed epoch, bytes32 root, string reason);
    event Claimed(address indexed account, uint256 amount, uint256 cumulative);

    Grilled token; GrillPantry pantry;
    address owner = address(0xA11CE); address poster = address(0xB0B); address guardian = address(0x6A2D);
    address alice = address(0xA1); address bob = address(0xB2);
    uint256 constant SUPPLY = 850_000_000 ether;
    uint256 t0;

    function setUp() public {
        vm.warp(1_800_000_000); t0 = block.timestamp;
        token = new Grilled("Grilled", "GRILLED");
        pantry = new GrillPantry(IERC20(address(token)), t0, SUPPLY, 200, 4, 100, owner, poster, guardian, 48 hours);
        token.transfer(address(pantry), SUPPLY);
    }

    function _two(address a, uint256 x, address b, uint256 y) internal pure returns (bytes32 r, bytes32[] memory pa, bytes32[] memory pb) {
        bytes32 la = L.leaf(a, x); bytes32 lb = L.leaf(b, y); r = L.pair(la, lb);
        pa = new bytes32[](1); pa[0] = lb; pb = new bytes32[](1); pb[0] = la;
    }

    // ---------- constructor validation
    function test_constructorRejectsBadParams() public {
        IERC20 t = IERC20(address(token));
        vm.expectRevert(GrillPantry.BadParams.selector); new GrillPantry(IERC20(address(0)), t0, SUPPLY, 200, 4, 100, owner, poster, guardian, 48 hours);
        vm.expectRevert(GrillPantry.BadParams.selector); new GrillPantry(t, t0, 0, 200, 4, 100, owner, poster, guardian, 48 hours);
        vm.expectRevert(GrillPantry.BadParams.selector); new GrillPantry(t, t0, SUPPLY, 10_001, 4, 100, owner, poster, guardian, 48 hours);
        vm.expectRevert(GrillPantry.BadParams.selector); new GrillPantry(t, t0, SUPPLY, 200, 4, 10_001, owner, poster, guardian, 48 hours);
        vm.expectRevert(GrillPantry.BadParams.selector); new GrillPantry(t, t0, SUPPLY, 200, 4, 100, owner, address(0), guardian, 48 hours);
        vm.expectRevert(GrillPantry.BadParams.selector); new GrillPantry(t, t0, SUPPLY, 200, 4, 100, owner, poster, address(0), 48 hours);
        vm.expectRevert(GrillPantry.BadParams.selector); new GrillPantry(t, t0, SUPPLY, 200, 4, 100, owner, poster, guardian, 59 minutes);
        vm.expectRevert(GrillPantry.BadParams.selector); new GrillPantry(t, t0, SUPPLY, 200, 4, 100, owner, poster, guardian, 15 days);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableInvalidOwner.selector, address(0)));
        new GrillPantry(t, t0, SUPPLY, 200, 4, 100, address(0), poster, guardian, 48 hours);
    }

    // ---------- deploy early: nothing released before start
    function test_futureStartReleasesNothing() public {
        GrillPantry p = new GrillPantry(IERC20(address(token)), t0 + 5 days, SUPPLY, 200, 4, 100, owner, poster, guardian, 48 hours);
        assertEq(p.released(), 0);
        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSelector(GrillPantry.OverRelease.selector, 1, 0));
        p.propose(bytes32(uint256(1)), 1, "");
        vm.warp(t0 + 5 days); assertEq(p.released(), 0);          // exactly at start
        vm.warp(t0 + 5 days + 1); assertGt(p.released(), 0);       // one second later
    }

    function test_zeroRootRejected() public {
        vm.warp(t0 + 1 weeks); vm.prank(poster);
        vm.expectRevert(GrillPantry.BadParams.selector);
        pantry.propose(bytes32(0), 1, "");
    }

    // ---------- events
    function test_events() public {
        vm.warp(t0 + 1 weeks);
        vm.expectEmit(true, false, false, true, address(pantry));
        emit Proposed(1, bytes32(uint256(7)), 5, uint64(block.timestamp + 48 hours), "uri");
        vm.prank(poster); pantry.propose(bytes32(uint256(7)), 5, "uri");
        vm.expectEmit(true, false, false, true, address(pantry));
        emit Vetoed(1, bytes32(uint256(7)), "bad");
        vm.prank(guardian); pantry.veto("bad");
    }

    // ---------- re-propose replaces pending, epochs count up, veto then re-propose works
    function test_reproposeAndEpochs() public {
        vm.warp(t0 + 1 weeks);
        vm.startPrank(poster);
        pantry.propose(bytes32(uint256(1)), 10, "a");
        pantry.propose(bytes32(uint256(2)), 20, "b"); // replaces the one under review
        vm.stopPrank();
        (bytes32 r,, , uint64 ep,) = pantry.pending();
        assertEq(r, bytes32(uint256(2))); assertEq(ep, 2); assertEq(pantry.epochCount(), 2);
        vm.prank(guardian); pantry.veto("nope");
        vm.warp(block.timestamp + 24 hours); // veto cooldown
        vm.prank(poster); pantry.propose(bytes32(uint256(3)), 30, "c");
        vm.warp(block.timestamp + 48 hours); pantry.activate();
        (bytes32 ar, uint256 at,, uint64 aep,) = pantry.active();
        assertEq(ar, bytes32(uint256(3))); assertEq(at, 30); assertEq(aep, 3);
    }

    function test_activateWithNothingPending() public {
        vm.expectRevert(GrillPantry.NothingPending.selector);
        pantry.activate();
        vm.prank(guardian);
        vm.expectRevert(GrillPantry.NothingPending.selector);
        pantry.veto("x");
    }

    // ---------- claim for someone else always pays the account, never the caller
    function test_claimForPaysAccount() public {
        vm.warp(t0 + 1 weeks);
        (bytes32 r, bytes32[] memory pa,) = _two(alice, 70 ether, bob, 30 ether);
        vm.prank(poster); pantry.propose(r, 100 ether, ""); vm.warp(block.timestamp + 48 hours);
        vm.expectEmit(true, false, false, true, address(pantry));
        emit Claimed(alice, 70 ether, 70 ether);
        vm.prank(bob); pantry.claim(alice, 70 ether, pa);
        assertEq(token.balanceOf(alice), 70 ether); assertEq(token.balanceOf(bob), 0);
    }

    function test_cumulativeLowerThanClaimedCantClaim() public {
        vm.warp(t0 + 1 weeks);
        (bytes32 r, bytes32[] memory pa,) = _two(alice, 70 ether, bob, 30 ether);
        vm.prank(poster); pantry.propose(r, 100 ether, ""); vm.warp(block.timestamp + 48 hours);
        pantry.claim(alice, 70 ether, pa);
        (bytes32 r2, bytes32[] memory pa2,) = _two(alice, 60 ether, bob, 50 ether); // a buggy root lowering alice
        vm.prank(poster); pantry.propose(r2, 110 ether, ""); vm.warp(block.timestamp + 48 hours);
        vm.expectRevert(GrillPantry.NothingToClaim.selector);
        pantry.claim(alice, 60 ether, pa2);
        assertEq(token.balanceOf(alice), 70 ether);
    }

    // ---------- reentrancy: a hook token tries to re-enter claim during the transfer
    function test_reentrancyBlocked() public {
        HookToken ht = new HookToken();
        GrillPantry p = new GrillPantry(IERC20(address(ht)), t0, SUPPLY, 200, 4, 100, owner, poster, guardian, 48 hours);
        ht.transfer(address(p), SUPPLY);
        vm.warp(t0 + 1 weeks);
        (bytes32 r, bytes32[] memory pa, bytes32[] memory pb) = _two(alice, 10 ether, bob, 10 ether);
        vm.prank(poster); p.propose(r, 20 ether, ""); vm.warp(block.timestamp + 48 hours);
        ht.arm(p, bob, 10 ether, pb);
        p.claim(alice, 10 ether, pa);
        assertTrue(ht.reentered()); assertFalse(ht.reentrySucceeded());
        assertEq(ht.balanceOf(bob), 0); assertEq(p.totalClaimed(), 10 ether);
    }

    // ---------- ownership: two-step handover behind the 48h timelock (red team H-2 / ops M3), no renounce
    function test_ownershipTwoStepTimelocked() public {
        vm.prank(owner); pantry.transferOwnership(alice);
        assertEq(pantry.owner(), owner);
        vm.prank(alice); vm.expectRevert(GrillPantry.TooEarly.selector); pantry.acceptOwnership();
        vm.warp(block.timestamp + 48 hours);
        vm.prank(bob); vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, bob)); pantry.acceptOwnership();
        vm.prank(alice); pantry.acceptOwnership();
        assertEq(pantry.owner(), alice);
        assertEq(pantry.ownerEta(), 0);
    }

    function test_guardianCancelsOwnershipHandover() public {
        vm.prank(owner); pantry.transferOwnership(alice);
        vm.prank(bob); vm.expectRevert(GrillPantry.NotOwnerOrGuardian.selector); pantry.cancelOwnershipTransfer();
        vm.prank(guardian); pantry.cancelOwnershipTransfer();
        vm.warp(block.timestamp + 48 hours);
        vm.prank(alice); vm.expectRevert(GrillPantry.BadParams.selector); pantry.acceptOwnership();
        assertEq(pantry.owner(), owner);
    }

    function test_ownershipHandoverExpires() public {
        vm.prank(owner); pantry.transferOwnership(alice);
        vm.warp(block.timestamp + 48 hours + 7 days + 1);
        vm.prank(alice); vm.expectRevert(GrillPantry.Expired.selector); pantry.acceptOwnership();
    }

    function test_ownershipTransferToZeroCancels() public {
        vm.prank(owner); pantry.transferOwnership(alice);
        vm.prank(owner); pantry.transferOwnership(address(0));
        assertEq(pantry.ownerEta(), 0);
        vm.warp(block.timestamp + 48 hours);
        vm.prank(alice); vm.expectRevert(); pantry.acceptOwnership();
    }

    function test_renounceDisabled() public {
        vm.prank(owner); vm.expectRevert(GrillPantry.NoRenounce.selector); pantry.renounceOwnership();
        assertEq(pantry.owner(), owner);
    }

    // ---------- timelock details
    function test_cancelAndRequeue() public {
        vm.prank(owner); pantry.queueConfig(alice, bob, 1 days);
        vm.prank(owner); pantry.cancelConfig();
        vm.warp(block.timestamp + 3 days);
        vm.expectRevert(GrillPantry.BadParams.selector); pantry.executeConfig();
        vm.prank(alice); vm.expectRevert(GrillPantry.NotOwnerOrGuardian.selector); pantry.cancelConfig();
    }

    // Red team H-2: a stolen/tricked owner queues "attacker is poster + guardian"; the honest guardian stops it.
    function test_guardianCancelsHostileConfig() public {
        vm.prank(owner); pantry.queueConfig(alice, alice, 1 hours);
        vm.prank(guardian); pantry.cancelConfig();
        vm.warp(block.timestamp + 48 hours);
        vm.expectRevert(GrillPantry.BadParams.selector); pantry.executeConfig();
        assertEq(pantry.poster(), poster); assertEq(pantry.guardian(), guardian);
    }

    // Red team L-2: a forgotten queued change can't be executed long after.
    function test_queuedConfigExpires() public {
        vm.prank(owner); pantry.queueConfig(alice, bob, 1 days);
        vm.warp(block.timestamp + 48 hours + 7 days + 1);
        vm.expectRevert(GrillPantry.Expired.selector); pantry.executeConfig();
        vm.warp(block.timestamp - 2); // just inside the grace period still works
        pantry.executeConfig();
        assertEq(pantry.poster(), alice);
    }

    // Red team M-3: after a veto the poster waits 24h, so a stolen poster key can't force an hourly veto race.
    function test_vetoCooldown() public {
        vm.warp(t0 + 1 weeks);
        vm.prank(poster); pantry.propose(bytes32(uint256(1)), 1, "");
        vm.prank(guardian); pantry.veto("bad");
        vm.prank(poster); vm.expectRevert(abi.encodeWithSelector(GrillPantry.CoolingDown.selector, block.timestamp + 24 hours)); pantry.propose(bytes32(uint256(2)), 1, "");
        vm.warp(block.timestamp + 24 hours);
        vm.prank(poster); pantry.propose(bytes32(uint256(2)), 1, "");
        (bytes32 r,,,,) = pantry.pending();
        assertEq(r, bytes32(uint256(2)));
    }

    function test_oldPosterLosesRightsAfterRotation() public {
        vm.prank(owner); pantry.queueConfig(alice, guardian, 48 hours);
        vm.warp(block.timestamp + 48 hours); pantry.executeConfig();
        vm.prank(poster); vm.expectRevert(GrillPantry.NotPoster.selector); pantry.propose(bytes32(uint256(1)), 0, "");
    }

    function test_newWindowAppliesToNextProposalOnly() public {
        vm.warp(t0 + 1 weeks);
        vm.prank(poster); pantry.propose(bytes32(uint256(1)), 1, "");
        (, , uint64 ready1,,) = pantry.pending();
        vm.prank(owner); pantry.queueConfig(poster, guardian, 1 hours);
        vm.warp(block.timestamp + 48 hours); pantry.executeConfig();
        (, , uint64 ready1b,,) = pantry.pending();
        assertEq(ready1, ready1b); // already-proposed root keeps its window
    }

    // ---------- fuzz: any single claim never exceeds the root's total, and claimed amount is exact
    function testFuzz_claimExact(uint96 a, uint96 b) public {
        vm.assume(a > 0 && b > 0);
        vm.warp(t0 + 52 weeks);
        uint256 total = uint256(a) + uint256(b);
        vm.assume(total <= pantry.released());
        (bytes32 r, bytes32[] memory pa, bytes32[] memory pb) = _two(alice, a, bob, b);
        vm.prank(poster); pantry.propose(r, total, ""); vm.warp(block.timestamp + 48 hours);
        pantry.claim(alice, a, pa); pantry.claim(bob, b, pb);
        assertEq(token.balanceOf(alice), a); assertEq(token.balanceOf(bob), b); assertEq(pantry.totalClaimed(), total);
    }
}

contract TeamVestingTest is Test {
    function test_cliffThenLinearVesting() public {
        vm.warp(1_800_000_000);
        Grilled t = new Grilled("Grilled", "GRILLED");
        address ben = address(0xBEEF);
        TeamVesting v = new TeamVesting(ben, uint64(block.timestamp), 365 days, 90 days);
        t.transfer(address(v), 50_000_000 ether);
        assertEq(v.releasable(address(t)), 0);
        vm.warp(block.timestamp + 90 days - 1); // nothing before the cliff
        assertEq(v.releasable(address(t)), 0);
        vm.warp(block.timestamp + 1);           // at the cliff: everything accrued since start (90/365)
        assertApproxEqAbs(v.releasable(address(t)), uint256(50_000_000 ether) * 90 / 365, 1 ether);
        vm.warp(block.timestamp - 90 days + 365 days / 2);
        assertApproxEqAbs(v.releasable(address(t)), 25_000_000 ether, 1 ether);
        v.release(address(t)); // anyone can trigger; tokens only go to the beneficiary
        assertApproxEqAbs(t.balanceOf(ben), 25_000_000 ether, 1 ether);
        vm.warp(block.timestamp + 365 days);
        v.release(address(t));
        assertEq(t.balanceOf(ben), 50_000_000 ether);
    }

    function test_vestingRenounceDisabledAndCliffBounded() public {
        TeamVesting v = new TeamVesting(address(0xBEEF), uint64(block.timestamp), 365 days, 90 days);
        vm.prank(address(0xBEEF)); vm.expectRevert(TeamVesting.NoRenounce.selector); v.renounceOwnership();
        vm.expectRevert(); new TeamVesting(address(0xBEEF), uint64(block.timestamp), 30 days, 90 days); // cliff > duration
    }
}

/// Guard (security review 2026-11-21): every constructor setting must be stored as given. A mutant once hard-wired
/// steadyBps to 1 and nothing caught it because all tests used the same values.
contract PantryImmutablesTest is Test {
    function testFuzz_constructorStoresEverything(uint16 lb, uint8 lw, uint16 sb, uint32 window) public {
        lb = uint16(bound(lb, 0, 10_000)); sb = uint16(bound(sb, 0, 10_000)); window = uint32(bound(window, 1 hours, 14 days));
        Grilled t = new Grilled("Grilled", "GRILLED");
        GrillPantry p = new GrillPantry(IERC20(address(t)), 1_900_000_000, 123 ether, lb, lw, sb, address(0xA11CE), address(0xB0B), address(0x6A2D), window);
        assertEq(address(p.token()), address(t)); assertEq(p.start(), 1_900_000_000); assertEq(p.pantrySupply(), 123 ether);
        assertEq(p.launchBps(), lb); assertEq(p.launchWeeks(), lw); assertEq(p.steadyBps(), sb);
        assertEq(p.owner(), address(0xA11CE)); assertEq(p.poster(), address(0xB0B)); assertEq(p.guardian(), address(0x6A2D)); assertEq(p.reviewWindow(), window);
    }

    function test_steadyWeekReleasesSteadyRate() public {
        vm.warp(1_800_000_000);
        Grilled t = new Grilled("Grilled", "GRILLED");
        GrillPantry p = new GrillPantry(IERC20(address(t)), block.timestamp, 1_000_000 ether, 200, 1, 100, address(0xA11CE), address(0xB0B), address(0x6A2D), 48 hours);
        uint256 afterLaunch = p.releasedAt(block.timestamp + 1 weeks);          // 2% of 1M = 20k
        uint256 afterSteady = p.releasedAt(block.timestamp + 2 weeks) - afterLaunch; // 1% of 980k = 9.8k
        assertEq(afterLaunch, 20_000 ether); assertEq(afterSteady, 9_800 ether);
    }
}
