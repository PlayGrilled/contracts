// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// @title $GRILLED test token (Base Sepolia only)
/// @notice Minimal fixed-supply ERC-20 for testing the game's holding tiers and multiplier before mainnet.
///         1,000,000,000 tokens are minted once to the deployer. No owner, no mint, no pause, no fees, no blacklist.
///         The real $GRILLED will be launched on Base mainnet separately; this contract has no value.
contract GrilledTest {
    string public constant name = "GRILLED (Base Sepolia test)";
    string public constant symbol = "GRILLED";
    uint8 public constant decimals = 18;
    uint256 public constant totalSupply = 1_000_000_000 ether;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    constructor() {
        balanceOf[msg.sender] = totalSupply;
        emit Transfer(address(0), msg.sender, totalSupply);
    }

    function transfer(address to, uint256 value) external returns (bool) {
        _transfer(msg.sender, to, value);
        return true;
    }

    function approve(address spender, uint256 value) external returns (bool) {
        allowance[msg.sender][spender] = value;
        emit Approval(msg.sender, spender, value);
        return true;
    }

    function transferFrom(address from, address to, uint256 value) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) {
            require(allowed >= value, "allowance");
            allowance[from][msg.sender] = allowed - value;
        }
        _transfer(from, to, value);
        return true;
    }

    function _transfer(address from, address to, uint256 value) internal {
        require(to != address(0), "zero address");
        uint256 bal = balanceOf[from];
        require(bal >= value, "balance");
        unchecked {
            balanceOf[from] = bal - value;
            balanceOf[to] += value; // can't overflow: total supply is fixed
        }
        emit Transfer(from, to, value);
    }
}
