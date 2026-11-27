// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

interface ILaunchNPM {
    struct MintParams {
        address token0; address token1; uint24 fee; int24 tickLower; int24 tickUpper;
        uint256 amount0Desired; uint256 amount1Desired; uint256 amount0Min; uint256 amount1Min;
        address recipient; uint256 deadline;
    }
    function createAndInitializePoolIfNecessary(address token0, address token1, uint24 fee, uint160 sqrtPriceX96) external payable returns (address pool);
    function mint(MintParams calldata params) external payable returns (uint256 tokenId, uint128 liquidity, uint256 amount0, uint256 amount1);
    function safeTransferFrom(address from, address to, uint256 tokenId) external;
}

interface ILaunchPool {
    function slot0() external view returns (uint160 sqrtPriceX96, int24 tick, uint16, uint16, uint16, uint8, bool);
    function swap(address recipient, bool zeroForOne, int256 amountSpecified, uint160 sqrtPriceLimitX96, bytes calldata data)
        external returns (int256 amount0, int256 amount1);
}

interface ILocker {
    function locked(uint256 tokenId) external view returns (bool);
}

/// @title GrillLauncher: the $GRILLED pool launch in ONE transaction
/// @notice Holds the liquidity allocation from deploy until launch, and can do exactly one thing with it: `launch()`.
///         In a single transaction it creates (or repairs) the 1% Uniswap v3 GRILLED/WETH pool at the chosen price, adds the
///         token-only position, locks it forever in the LpFeeLocker, and burns any leftover dust. Nothing can be front-run between those steps, and someone creating the pool first can't block it.
///  - Only the operator (launch wallet) or the Treasury Safe can launch, only once, and not before `notBefore`.
///  - The start price must fall inside bounds fixed at deploy, so even a stolen launch key can't launch at a giveaway price.
///  - If someone created the pool first, it's repaired to our price. If they also placed WETH bids in the way, we sell into
///    them (always at prices above ours, up to half the allocation, proceeds to Ops) and launch at whatever higher price that
///    reaches. So the launch can't be blocked, and it never starts cheaper than our price.
///  - The position's range is computed on chain from the final price, so it's always token-only.
///  - There is no other way to move the tokens out: no withdraw, no owner, no upgrade.
contract GrillLauncher is ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint24 public constant FEE = 10_000;         // 1% pool
    int24 public constant SPACING = 200;         // its tick spacing
    int24 public constant MAX_TICK = 887_200;    // largest multiple of 200 inside Uniswap's range
    // While repairing a pre-set price we may sell into an outsider's WETH bids, always at prices at or above our own start
    // price (proceeds go to the Ops Safe). That's no worse than being sniped in the first block, and it means blocking the
    // launch would cost an attacker buying up to half the pool at a premium. At most half the allocation can go this way.
    uint256 public constant REPAIR_MAX_BPS = 5_000;

    IERC20 public immutable token;
    address public immutable weth;
    ILaunchNPM public immutable npm;
    address public immutable locker;
    address public immutable operator;
    address public immutable treasury;
    address public immutable repairProceeds;     // where WETH from a price repair goes (the Ops Safe)
    uint256 public immutable notBefore;
    uint160 public immutable minSqrtPrice;       // bounds on the start price, in the pool's own orientation
    uint160 public immutable maxSqrtPrice;
    bool public immutable tokenIs0;

    bool public launched;
    address public pool;
    uint256 public lpTokenId;
    bool private repairing;                      // the swap callback only pays during a price repair, and only in GRILLED

    event Launched(address indexed pool, uint256 indexed lpTokenId, uint160 sqrtPriceX96, int24 tickLower, int24 tickUpper,
        uint256 liquidityTokens, uint256 repairSold, uint256 burned);

    error NotAllowed();
    error AlreadyLaunched();
    error TooEarly();
    error PriceOutOfBounds();
    error PriceNotRepaired();
    error BadRange();
    error NotLocked();
    error BadCallback();
    error BadParams();

    constructor(
        IERC20 token_, address weth_, ILaunchNPM npm_, address locker_, address operator_, address treasury_,
        address repairProceeds_, uint256 notBefore_, uint160 minSqrtPrice_, uint160 maxSqrtPrice_
    ) {
        if (address(token_) == address(0) || weth_ == address(0) || address(npm_) == address(0) || locker_ == address(0)) revert BadParams();
        if (operator_ == address(0) || treasury_ == address(0) || repairProceeds_ == address(0)) revert BadParams();
        if (minSqrtPrice_ == 0 || minSqrtPrice_ > maxSqrtPrice_) revert BadParams();
        token = token_; weth = weth_; npm = npm_; locker = locker_; operator = operator_; treasury = treasury_;
        repairProceeds = repairProceeds_; notBefore = notBefore_;
        minSqrtPrice = minSqrtPrice_; maxSqrtPrice = maxSqrtPrice_;
        tokenIs0 = address(token_) < weth_;
    }

    /// @param sqrtPriceX96 our start price (pool orientation), within the deploy-time bounds.
    function launch(uint160 sqrtPriceX96) external nonReentrant returns (uint256 tokenId) {
        if (msg.sender != operator && msg.sender != treasury) revert NotAllowed();
        if (launched) revert AlreadyLaunched();
        if (block.timestamp < notBefore) revert TooEarly();
        if (sqrtPriceX96 < minSqrtPrice || sqrtPriceX96 > maxSqrtPrice) revert PriceOutOfBounds();
        launched = true;

        (address t0, address t1) = tokenIs0 ? (address(token), weth) : (weth, address(token));
        address p = npm.createAndInitializePoolIfNecessary(t0, t1, FEE, sqrtPriceX96);
        pool = p;
        uint256 sold = _repair(p, sqrtPriceX96);
        (int24 tickLower, int24 tickUpper) = _range(p);
        uint256 liq;
        (tokenId, liq) = _mintAndLock(t0, t1, tickLower, tickUpper);

        // Rounding dust from the mint: burn it so nothing is left here.
        uint256 dust = token.balanceOf(address(this));
        if (dust > 0) token.safeTransfer(0x000000000000000000000000000000000000dEaD, dust);
        emit Launched(p, tokenId, sqrtPriceX96, tickLower, tickUpper, liq, sold, dust);
    }

    /// Someone created the pool first at another price: move it to ours. With nobody else holding $GRILLED yet, the only
    /// liquidity an outsider can add is WETH bids; we may sell into those (at prices at or above ours) up to REPAIR_MAX_BPS.
    function _repair(address p, uint160 target) private returns (uint256 sold) {
        (uint160 cur,,,,,,) = ILaunchPool(p).slot0();
        if (cur == target) return 0;
        uint256 before = token.balanceOf(address(this));
        uint256 cap = before * REPAIR_MAX_BPS / 10_000;
        repairing = true;
        ILaunchPool(p).swap(repairProceeds, target < cur, int256(cap > 0 ? cap : 1), target, "");
        repairing = false;
        (cur,,,,,,) = ILaunchPool(p).slot0();
        // Never cheaper than ours. (A higher price is fine: it means bids above ours were filled.) In pool terms GRILLED is
        // pricier when sqrtPrice is higher if it's token0, lower if it's token1.
        if (tokenIs0 ? cur < target : cur > target) revert PriceNotRepaired();
        sold = before - token.balanceOf(address(this));
    }

    /// Token-only range from the current tick: just above it (token0) or at/below it (token1), out to the edge.
    function _range(address p) private view returns (int24 lo, int24 hi) {
        (, int24 tick,,,,,) = ILaunchPool(p).slot0();
        int24 fl = tick / SPACING * SPACING;
        if (tick < 0 && fl != tick) fl -= SPACING; // floor, not truncate
        (lo, hi) = tokenIs0 ? (fl + SPACING, MAX_TICK) : (-MAX_TICK, fl);
        if (lo >= hi || lo < -MAX_TICK || hi > MAX_TICK) revert BadRange();
    }

    function _mintAndLock(address t0, address t1, int24 lo, int24 hi) private returns (uint256 tokenId, uint256 used) {
        uint256 amount = token.balanceOf(address(this));
        token.forceApprove(address(npm), amount);
        uint256 used0; uint256 used1;
        (tokenId,, used0, used1) = npm.mint(ILaunchNPM.MintParams(t0, t1, FEE, lo, hi,
            tokenIs0 ? amount : 0, tokenIs0 ? 0 : amount, 0, 0, address(this), block.timestamp));
        token.forceApprove(address(npm), 0);
        npm.safeTransferFrom(address(this), locker, tokenId);
        if (!ILocker(locker).locked(tokenId)) revert NotLocked();
        lpTokenId = tokenId;
        used = tokenIs0 ? used0 : used1;
    }

    /// Uniswap pays out first, then asks us to pay in. Only our pool, only while repairing, and only in GRILLED.
    function uniswapV3SwapCallback(int256 amount0Delta, int256 amount1Delta, bytes calldata) external {
        if (msg.sender != pool || !repairing) revert BadCallback();
        int256 tokenOwed = tokenIs0 ? amount0Delta : amount1Delta;
        int256 wethOwed = tokenIs0 ? amount1Delta : amount0Delta;
        if (wethOwed > 0) revert BadCallback();
        if (tokenOwed > 0) token.safeTransfer(msg.sender, uint256(tokenOwed));
    }
}
