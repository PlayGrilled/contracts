// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {LpFeeLocker, INonfungiblePositionManager} from "../src/LpFeeLocker.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";

contract MockNPM {
    address public lastRecipient;
    uint256 public lastId;

    function send(address to, uint256 id) external {
        require(IERC721Receiver(to).onERC721Received(msg.sender, msg.sender, id, "") == IERC721Receiver.onERC721Received.selector);
    }

    function collect(INonfungiblePositionManager.CollectParams calldata p) external payable returns (uint256, uint256) {
        lastRecipient = p.recipient;
        lastId = p.tokenId;
        return (1, 2);
    }
}

contract LpFeeLockerTest is Test {
    function test_locksAndCollectsToRecipientOnly() public {
        MockNPM npm = new MockNPM();
        address ops = address(0x0995);
        LpFeeLocker locker = new LpFeeLocker(INonfungiblePositionManager(address(npm)), ops);
        // only the position manager can deposit
        vm.expectRevert(LpFeeLocker.NotPositionManager.selector);
        locker.onERC721Received(address(this), address(this), 7, "");
        npm.send(address(locker), 7);
        assertTrue(locker.locked(7));
        assertEq(locker.positionCount(), 1);
        vm.expectRevert(LpFeeLocker.NotLocked.selector);
        locker.collect(8);
        vm.prank(address(0xBAD));
        (uint256 a, uint256 b) = locker.collect(7); // anyone can trigger; fees always go to ops
        assertEq(npm.lastRecipient(), ops);
        assertEq(npm.lastId(), 7);
        assertEq(a + b, 3);
    }
}
