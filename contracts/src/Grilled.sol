// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Permit.sol";

/// @title $GRILLED
/// @notice Fixed supply of 1,000,000,000, minted once to the deployer, who distributes it at launch:
///         85% to the GrillPantry (mined only through gameplay), 10% to the liquidity pool, 5% to a team vesting wallet.
///         No owner, no mint, no burn hooks, no fees, no blacklist, no pause.
contract Grilled is ERC20, ERC20Permit {
    uint256 public constant SUPPLY = 1_000_000_000 ether;

    constructor(string memory name_, string memory symbol_) ERC20(name_, symbol_) ERC20Permit(name_) {
        _mint(msg.sender, SUPPLY);
    }
}
