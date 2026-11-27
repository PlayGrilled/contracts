// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {Grilled} from "../../src/Grilled.sol";
import {GrillPantry} from "../../src/GrillPantry.sol";
import {LpFeeLocker, INonfungiblePositionManager} from "../../src/LpFeeLocker.sol";
import {TeamVesting} from "../../src/TeamVesting.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

interface INPM {
    struct MintParams { address token0; address token1; uint24 fee; int24 tickLower; int24 tickUpper; uint256 amount0Desired; uint256 amount1Desired; uint256 amount0Min; uint256 amount1Min; address recipient; uint256 deadline; }
    struct DecreaseLiquidityParams { uint256 tokenId; uint128 liquidity; uint256 amount0Min; uint256 amount1Min; uint256 deadline; }
    function createAndInitializePoolIfNecessary(address, address, uint24, uint160) external payable returns (address);
    function mint(MintParams calldata) external payable returns (uint256, uint128, uint256, uint256);
    function safeTransferFrom(address, address, uint256) external;
    function ownerOf(uint256) external view returns (address);
    function decreaseLiquidity(DecreaseLiquidityParams calldata) external payable returns (uint256, uint256);
    function positions(uint256) external view returns (uint96, address, address, address, uint24, int24, int24, uint128, uint256, uint256, uint128, uint128);
}
interface IRouter02 {
    struct ExactInputSingleParams { address tokenIn; address tokenOut; uint24 fee; address recipient; uint256 amountIn; uint256 amountOutMinimum; uint160 sqrtPriceLimitX96; }
    function exactInputSingle(ExactInputSingleParams calldata) external payable returns (uint256);
}
interface IWETH is IERC20 { function deposit() external payable; }
interface IPool { function slot0() external view returns (uint160, int24, uint16, uint16, uint16, uint8, bool); }

/// The real launch, rehearsed on a fork of Base mainnet with the real Uniswap v3 contracts. No real money.
/// Runs only when BASE_RPC is set:  BASE_RPC=https://mainnet.base.org forge test --match-path test/fork/*
contract LaunchForkTest is Test {
    INPM constant NPM = INPM(0x03a520b32C04BF3bEEf7BEb72E919cf822Ed34f1);
    IRouter02 constant ROUTER = IRouter02(0x2626664c2603336E57B271c5C0b26F421741e481);
    IWETH constant WETH = IWETH(0x4200000000000000000000000000000000000006);
    uint24 constant FEE = 10_000;
    uint256 constant SQRT_TOKEN0 = 2498287050533352576647168;          // tick -207300
    uint256 constant SQRT_TOKEN1 = 2512562250753355584994622568398848; // tick 207300

    address ops = address(0x0995);
    address treasury = address(0x7EA5);
    address buyer = address(0xB0B0);
    Grilled token; GrillPantry pantry; LpFeeLocker locker; TeamVesting vesting; uint256 tokenId; address pool;
    bool on;

    function setUp() public {
        string memory rpc = vm.envOr("BASE_RPC", string(""));
        if (bytes(rpc).length == 0) return;
        uint256 blk = vm.envOr("FORK_BLOCK", uint256(0)); // pin a block to make runs reproducible (and cached)
        if (blk > 0) vm.createSelectFork(rpc, blk); else vm.createSelectFork(rpc);
        on = true;
        token = new Grilled("Grilled", "GRILLED");
        vesting = new TeamVesting(ops, uint64(block.timestamp), 365 days, 90 days);
        pantry = new GrillPantry(IERC20(address(token)), block.timestamp + 3 days, 850_000_000 ether, 50, 0, 50, treasury, address(this), treasury, 48 hours);
        locker = new LpFeeLocker(INonfungiblePositionManager(address(NPM)), ops);
        token.transfer(address(pantry), 850_000_000 ether);
        token.transfer(address(vesting), 50_000_000 ether);

        // Pool at 1 ETH starting value, token-only position above (token0) or below (token1) the start price.
        bool tokenIs0 = address(token) < address(WETH);
        (address t0, address t1) = tokenIs0 ? (address(token), address(WETH)) : (address(WETH), address(token));
        uint160 sqrtP = tokenIs0 ? uint160(SQRT_TOKEN0) : uint160(SQRT_TOKEN1); // start 100 ticks clear of the range edge
        pool = NPM.createAndInitializePoolIfNecessary(t0, t1, FEE, sqrtP);
        token.approve(address(NPM), 100_000_000 ether);
        (tokenId,,,) = NPM.mint(INPM.MintParams({
            token0: t0, token1: t1, fee: FEE,
            tickLower: tokenIs0 ? int24(-207200) : int24(-887200), tickUpper: tokenIs0 ? int24(887200) : int24(207200),
            amount0Desired: tokenIs0 ? 100_000_000 ether : 0, amount1Desired: tokenIs0 ? 0 : 100_000_000 ether,
            amount0Min: 0, amount1Min: 0, recipient: address(this), deadline: block.timestamp
        }));
        NPM.safeTransferFrom(address(this), address(locker), tokenId);
        // Sweep rounding dust left by the mint (burned) so the deployer holds nothing.
        uint256 dust = token.balanceOf(address(this));
        if (dust > 0) token.transfer(address(0xdEaD), dust);
    }

    function test_fork_launchSet() public {
        if (!on) return;
        // supply is where it should be
        assertEq(token.balanceOf(address(pantry)), 850_000_000 ether);
        assertEq(token.balanceOf(address(vesting)), 50_000_000 ether);
        assertEq(token.balanceOf(address(this)), 0, "deployer holds nothing after launch");
        assertEq(NPM.ownerOf(tokenId), address(locker));
        assertTrue(locker.locked(tokenId));
        // pantry can't pay anything before start (deploy-early safety)
        assertEq(pantry.released(), 0);
    }

    function test_fork_buySellAndFees() public {
        if (!on) return;
        vm.deal(buyer, 10 ether);
        vm.startPrank(buyer);
        uint256 got = ROUTER.exactInputSingle{value: 0.5 ether}(IRouter02.ExactInputSingleParams({
            tokenIn: address(WETH), tokenOut: address(token), fee: FEE, recipient: buyer, amountIn: 0.5 ether, amountOutMinimum: 0, sqrtPriceLimitX96: 0 }));
        assertGt(got, 10_000_000 ether, "0.5 ETH buys a big chunk at a 1 ETH start");
        token.approve(address(ROUTER), got / 2);
        uint256 back = ROUTER.exactInputSingle(IRouter02.ExactInputSingleParams({
            tokenIn: address(token), tokenOut: address(WETH), fee: FEE, recipient: buyer, amountIn: got / 2, amountOutMinimum: 0, sqrtPriceLimitX96: 0 }));
        assertGt(back, 0);
        vm.stopPrank();
        // anyone can collect; fees always land at ops
        uint256 opsWethBefore = WETH.balanceOf(ops); uint256 opsTokBefore = token.balanceOf(ops);
        vm.prank(address(0xBAD)); locker.collect(tokenId);
        assertGt(WETH.balanceOf(ops) - opsWethBefore, 0, "ETH-side fees to ops");
        assertGt(token.balanceOf(ops) - opsTokBefore, 0, "token-side fees to ops");
    }

    function test_fork_liquidityCannotBeRemoved() public {
        if (!on) return;
        (,,,,,,, uint128 liq,,,,) = NPM.positions(tokenId);
        // the deployer (or anyone but the locker) can't touch the position
        vm.expectRevert();
        NPM.decreaseLiquidity(INPM.DecreaseLiquidityParams(tokenId, liq, 0, 0, block.timestamp));
        // and the locker exposes no function that could do it: its only external functions are collect + views
        vm.expectRevert();
        NPM.safeTransferFrom(address(locker), address(this), tokenId);
        assertEq(NPM.ownerOf(tokenId), address(locker));
    }

    function test_fork_frontRunPoolIsDetectable() public {
        if (!on) return;
        (, int24 tick,,,,,) = IPool(pool).slot0();
        emit log_named_int("start tick", tick);
        // Within one tick of our target (the off-chain sqrt price is rounded down), and on the correct side of the range.
        // Clear of the token-only range on the correct side, so the position holds only $GRILLED.
        assertTrue(address(token) < address(WETH) ? tick < -207200 : tick >= 207200, "pool starts outside the range");
        assertTrue(address(token) < address(WETH) ? tick >= -207301 : tick <= 207301, "pool starts at our price");
    }
}
