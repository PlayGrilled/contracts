// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Grilled} from "../../src/Grilled.sol";
import {GrillPantry} from "../../src/GrillPantry.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// Property harness shared by Medusa (property_*) and Echidna (echidna_*). The fuzzer calls the action functions in random
/// order with random arguments and random time jumps; the properties must hold after every call.
contract PantryProps {
    Grilled public token;
    GrillPantry public pantry;
    uint256 constant SUPPLY = 850_000_000 ether;
    address[3] users = [address(0x1001), address(0x1002), address(0x1003)];
    uint256[3] cum;      // cumulative amounts in the ACTIVE root (as far as the harness knows)
    uint256[3] pend;     // in the pending root
    bytes32 pendRoot;
    uint256 public claims;

    constructor() {
        token = new Grilled("Grilled", "GRILLED");
        // the harness is owner, poster and guardian so the fuzzer can drive every role
        pantry = new GrillPantry(IERC20(address(token)), block.timestamp, SUPPLY, 200, 4, 100, address(this), address(this), address(this), 1 hours);
        token.transfer(address(pantry), SUPPLY);
    }

    function _leaf(address a, uint256 x) internal pure returns (bytes32) { return keccak256(bytes.concat(keccak256(abi.encode(a, x)))); }
    function _h(bytes32 a, bytes32 b) internal pure returns (bytes32) { return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a)); }
    function _root(uint256[3] memory v) internal view returns (bytes32) { return _h(_h(_leaf(users[0], v[0]), _leaf(users[1], v[1])), _leaf(users[2], v[2])); }
    function _proof(uint256 i, uint256[3] memory v) internal view returns (bytes32[] memory p) {
        bytes32 l0 = _leaf(users[0], v[0]); bytes32 l1 = _leaf(users[1], v[1]); bytes32 l2 = _leaf(users[2], v[2]);
        if (i == 2) { p = new bytes32[](1); p[0] = _h(l0, l1); } else { p = new bytes32[](2); p[0] = i == 0 ? l1 : l0; p[1] = l2; }
    }

    // ---------------- actions
    function propose(uint96 a, uint96 b, uint96 c, bool greedy) public {
        uint256[3] memory v = [cum[0] + a, cum[1] + b, cum[2] + c];
        uint256 sum = v[0] + v[1] + v[2];
        (, uint256 activeTotal,,,) = pantry.active();
        uint256 total = greedy ? sum / 2 : sum;   // greedy = a buggy server declaring less than the leaves add up to
        if (total < activeTotal) total = activeTotal;
        try pantry.propose(_root(v), total, "") { pend = v; pendRoot = _root(v); } catch {}
    }

    function veto() public { try pantry.veto("fuzz") { pendRoot = bytes32(0); } catch {} }

    function activate() public { _syncActivation(); try pantry.activate() {} catch {} }

    function claim(uint8 who) public {
        _syncActivation();
        uint256 i = who % 3;
        try pantry.claim(users[i], cum[i], _proof(i, cum)) { claims++; } catch {}
    }

    function _syncActivation() internal {
        (bytes32 r,, uint64 readyAt,,) = pantry.pending();
        if (r != bytes32(0) && r == pendRoot && block.timestamp >= readyAt) { cum = pend; pendRoot = bytes32(0); }
    }

    // ---------------- properties (Medusa: property_*, Echidna: echidna_*)
    function property_claimsWithinRelease() public view returns (bool) { return pantry.totalClaimed() <= pantry.released(); }
    function property_claimsWithinActiveTotal() public view returns (bool) { (, uint256 t,,,) = pantry.active(); return pantry.totalClaimed() <= t; }
    function property_conservation() public view returns (bool) { return token.balanceOf(address(pantry)) + pantry.totalClaimed() == SUPPLY; }
    function property_perUser() public view returns (bool) {
        for (uint256 i; i < 3; i++) if (token.balanceOf(users[i]) != pantry.claimed(users[i])) return false;
        return true;
    }
    function property_releasedBounded() public view returns (bool) { return pantry.released() <= SUPPLY; }

    function echidna_claimsWithinRelease() public view returns (bool) { return property_claimsWithinRelease(); }
    function echidna_claimsWithinActiveTotal() public view returns (bool) { return property_claimsWithinActiveTotal(); }
    function echidna_conservation() public view returns (bool) { return property_conservation(); }
    function echidna_perUser() public view returns (bool) { return property_perUser(); }
    function echidna_releasedBounded() public view returns (bool) { return property_releasedBounded(); }
}
