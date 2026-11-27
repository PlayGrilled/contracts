// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {GrilledTest} from "../src/GrilledTest.sol";

contract GrilledTestTest {
    GrilledTest t;
    address constant BOB = address(0xB0B);

    function setUp() public { t = new GrilledTest(); }

    function test_supplyToDeployer() public view {
        require(t.totalSupply() == 1e27, "supply");
        require(t.balanceOf(address(this)) == 1e27, "deployer balance");
    }

    function test_transfer() public {
        t.transfer(BOB, 5 ether);
        require(t.balanceOf(BOB) == 5 ether, "bob");
        require(t.balanceOf(address(this)) == 1e27 - 5 ether, "me");
    }

    function test_cannotOverspend() public {
        (bool ok,) = address(t).call(abi.encodeCall(t.transfer, (BOB, 1e27 + 1)));
        require(!ok, "should revert");
    }

    function test_transferFromNeedsAllowance() public {
        Spender s = new Spender();
        (bool ok,) = address(s).call(abi.encodeCall(Spender.pull, (t, address(this), BOB, 1)));
        require(!ok, "no allowance should revert");
        t.approve(address(s), 10);
        s.pull(t, address(this), BOB, 10);
        require(t.balanceOf(BOB) == 10 && t.allowance(address(this), address(s)) == 0, "pulled");
    }
}

contract Spender {
    function pull(GrilledTest t, address from, address to, uint256 v) external { t.transferFrom(from, to, v); }
}
