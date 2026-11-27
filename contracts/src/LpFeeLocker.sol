// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";

interface INonfungiblePositionManager {
    struct CollectParams {
        uint256 tokenId;
        address recipient;
        uint128 amount0Max;
        uint128 amount1Max;
    }

    function collect(CollectParams calldata params) external payable returns (uint256 amount0, uint256 amount1);
}

/// @title LpFeeLocker
/// @notice Holds Uniswap v3 liquidity positions forever. Liquidity can never be removed: this contract has no function that
///         decreases liquidity or transfers a position out. Anyone can call `collect` to send the trading fees the
///         positions earned to `feeRecipient` (the project's Ops Safe).
contract LpFeeLocker is IERC721Receiver {
    INonfungiblePositionManager public immutable positionManager;
    address public immutable feeRecipient;
    uint256[] public positions;
    mapping(uint256 => bool) public locked;

    event Locked(uint256 indexed tokenId, address from);
    event Collected(uint256 indexed tokenId, uint256 amount0, uint256 amount1);

    error NotPositionManager();
    error NotLocked();

    constructor(INonfungiblePositionManager positionManager_, address feeRecipient_) {
        require(address(positionManager_) != address(0) && feeRecipient_ != address(0), "zero");
        positionManager = positionManager_;
        feeRecipient = feeRecipient_;
    }

    function onERC721Received(address, address from, uint256 tokenId, bytes calldata) external returns (bytes4) {
        if (msg.sender != address(positionManager)) revert NotPositionManager();
        locked[tokenId] = true;
        positions.push(tokenId);
        emit Locked(tokenId, from);
        return IERC721Receiver.onERC721Received.selector;
    }

    function collect(uint256 tokenId) external returns (uint256 amount0, uint256 amount1) {
        if (!locked[tokenId]) revert NotLocked();
        (amount0, amount1) = positionManager.collect(
            INonfungiblePositionManager.CollectParams(tokenId, feeRecipient, type(uint128).max, type(uint128).max)
        );
        emit Collected(tokenId, amount0, amount1);
    }

    function positionCount() external view returns (uint256) {
        return positions.length;
    }
}
