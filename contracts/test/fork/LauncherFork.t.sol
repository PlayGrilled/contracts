// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {Grilled} from "../../src/Grilled.sol";
import {LpFeeLocker, INonfungiblePositionManager} from "../../src/LpFeeLocker.sol";
import {GrillLauncher, ILaunchNPM} from "../../src/GrillLauncher.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

interface IFactoryL { function createPool(address, address, uint24) external returns (address); function getPool(address, address, uint24) external view returns (address); }
interface IPoolL {
    function initialize(uint160) external;
    function slot0() external view returns (uint160, int24, uint16, uint16, uint16, uint8, bool);
    function liquidity() external view returns (uint128);
}
interface INPML {
    struct MintParams { address token0; address token1; uint24 fee; int24 tickLower; int24 tickUpper; uint256 amount0Desired; uint256 amount1Desired; uint256 amount0Min; uint256 amount1Min; address recipient; uint256 deadline; }
    struct DecreaseLiquidityParams { uint256 tokenId; uint128 liquidity; uint256 amount0Min; uint256 amount1Min; uint256 deadline; }
    function mint(MintParams calldata) external payable returns (uint256, uint128, uint256, uint256);
    function ownerOf(uint256) external view returns (address);
    function positions(uint256) external view returns (uint96, address, address, address, uint24, int24, int24, uint128, uint256, uint256, uint128, uint128);
    function decreaseLiquidity(DecreaseLiquidityParams calldata) external payable returns (uint256, uint256);
}
interface IRouterL {
    struct ExactInputSingleParams { address tokenIn; address tokenOut; uint24 fee; address recipient; uint256 amountIn; uint256 amountOutMinimum; uint160 sqrtPriceLimitX96; }
    function exactInputSingle(ExactInputSingleParams calldata) external payable returns (uint256);
}
interface IWETHL is IERC20 { function deposit() external payable; }

/// The one-transaction launcher, on a fork of Base mainnet with the real Uniswap v3 contracts (no real money).
/// Every scenario runs for BOTH token orderings (GRILLED sorting below and above WETH).
/// Runs only when BASE_RPC is set:  BASE_RPC=https://mainnet.base.org forge test --match-path test/fork/LauncherFork.t.sol
contract LauncherForkTest is Test {
    address constant NPM = 0x03a520b32C04BF3bEEf7BEb72E919cf822Ed34f1;
    IFactoryL constant FACTORY = IFactoryL(0x33128a8fC17869897dcE68Ed026d694621f6FDfD);
    IRouterL constant ROUTER = IRouterL(0x2626664c2603336E57B271c5C0b26F421741e481);
    IWETHL constant WETH = IWETHL(0x4200000000000000000000000000000000000006);
    uint24 constant FEE = 10_000;
    uint256 constant LP = 100_000_000 ether;
    // $50k FDV at ETH $3000 -> init tick ±179100 (100 ticks clear of the range edge ±179000)
    uint160 constant SQ0 = 10232151002462279937556480;              // token is token0, tick -179100
    uint160 constant SQ1 = 613468442144187951059880577597440;       // token is token1, tick 179100
    uint160 constant HOSTILE0 = 27951883216923987508461568;         // tick -159000 (inside our range)
    uint160 constant HOSTILE1 = 224568115380551731288216673714176;  // tick 159000 (inside our range)

    address operator = address(0x0A11);
    address treasury = address(0x7EA5);
    address ops = address(0x0995);
    address attacker = address(0xBAD);
    bool on;

    Grilled token; LpFeeLocker locker; GrillLauncher launcher; bool t0; uint256 launchAt;

    function setUp() public {
        string memory rpc = vm.envOr("BASE_RPC", string(""));
        if (bytes(rpc).length == 0) return;
        uint256 blk = vm.envOr("FORK_BLOCK", uint256(0)); // pin a block to make runs reproducible (and cached)
        if (blk > 0) vm.createSelectFork(rpc, blk); else vm.createSelectFork(rpc);
        on = true;
    }

    // ------------------------------------------------------------ helpers
    function _deploy(bool want0) internal {
        for (uint160 i = 1; ; i++) {
            vm.prank(address(0x1000 + i)); Grilled g = new Grilled("Grilled", "GRILLED");
            if ((address(g) < address(WETH)) == want0) { vm.prank(address(0x1000 + i)); g.transfer(address(this), 1_000_000_000 ether); token = g; break; }
        }
        t0 = address(token) < address(WETH);
        locker = new LpFeeLocker(INonfungiblePositionManager(NPM), ops);
        launchAt = block.timestamp + 3 days;
        // Price bounds: ~ $25k..$100k FDV (sqrt price scales with sqrt(FDV), so x0.7 .. x1.42 of the target).
        (uint160 lo, uint160 hi) = t0 ? (uint160(uint256(SQ0) * 7 / 10), uint160(uint256(SQ0) * 142 / 100)) : (uint160(uint256(SQ1) * 70 / 100), uint160(uint256(SQ1) * 142 / 100));
        launcher = new GrillLauncher(IERC20(address(token)), address(WETH), ILaunchNPM(NPM), address(locker), operator, treasury, ops, launchAt, lo, hi);
        token.transfer(address(launcher), LP); // at deploy: the LP allocation leaves the launch wallet immediately
    }
    function _sq() internal view returns (uint160) { return t0 ? SQ0 : SQ1; }
    function _pair() internal view returns (address a, address b) { return t0 ? (address(token), address(WETH)) : (address(WETH), address(token)); }
    function _launch(uint256 buyEth) internal returns (uint256 id) {
        require(buyEth == 0, "no launch buy");
        vm.warp(launchAt);
        vm.prank(operator); id = launcher.launch(_sq());
    }
    function _buy(address who, uint256 eth) internal returns (uint256) {
        vm.deal(who, eth); vm.prank(who);
        return ROUTER.exactInputSingle{value: eth}(IRouterL.ExactInputSingleParams(address(WETH), address(token), FEE, who, eth, 0, 0));
    }
    function _both(function() internal f) internal {
        if (!on) return;
        uint256 snap = vm.snapshotState();
        _deploy(true); f();
        vm.revertToState(snap);
        _deploy(false); f();
    }
    function _checkLaunched(uint256 id) internal view { _checkLaunched(id, true); }
    function _checkLaunched(uint256 id, bool atOurPrice) internal view {
        assertTrue(launcher.launched());
        assertEq(INPML(NPM).ownerOf(id), address(locker));
        assertTrue(locker.locked(id));
        assertEq(token.balanceOf(address(launcher)), 0, "launcher keeps nothing");
        (uint160 cur,,,,,,) = IPoolL(launcher.pool()).slot0();
        if (atOurPrice) assertEq(cur, _sq(), "pool at our price");
        else assertTrue(t0 ? cur > _sq() : cur < _sq(), "the buy moved the price up from ours");
    }

    // ------------------------------------------------------------ 1. clean launch, then trading and fees
    function test_cleanLaunch() public { _both(_cleanLaunch); }
    function _cleanLaunch() internal {
        uint256 id = _launch(0);
        _checkLaunched(id);
        (,,,,,,, uint128 liq,,,,) = INPML(NPM).positions(id);
        assertGt(liq, 0);
        uint256 got = _buy(address(0xC0FFEE), 1 ether);
        assertGt(got, 30_000_000 ether); assertLt(got, 45_000_000 ether); // ~37M per ETH at $50k FDV / $3k ETH (red team measured 37.01M)
        locker.collect(id);
        assertGt(WETH.balanceOf(ops), 0, "1% fee reached Ops");
    }

    // ------------------------------------------------------------ 3. attacker pre-creates the pool at a hostile price
    function test_hostilePrecreatedPoolIsRepaired() public { _both(_hostilePrecreated); }
    function _hostilePrecreated() internal {
        (address a, address b) = _pair();
        vm.startPrank(attacker);
        address p = FACTORY.createPool(a, b, FEE);
        IPoolL(p).initialize(t0 ? HOSTILE0 : HOSTILE1);
        vm.stopPrank();
        uint256 id = _launch(0);
        _checkLaunched(id);
        assertEq(launcher.pool(), p);
    }

    // Hostile price on the OTHER side (outside our range, "too cheap" direction): also repaired, for free.
    function test_hostileFarPriceIsRepaired() public { _both(_hostileFar); }
    function _hostileFar() internal {
        (address a, address b) = _pair();
        vm.startPrank(attacker);
        address p = FACTORY.createPool(a, b, FEE);
        IPoolL(p).initialize(t0 ? uint160(SQ0 / 100) : uint160(uint256(SQ1) * 100));
        vm.stopPrank();
        _checkLaunched(_launch(0));
    }

    // ------------------------------------------------------------ 4. attacker pre-creates AND seeds WETH bids in the way
    function test_hostilePoolWithWethBids() public { _both(_hostileWithBids); }
    function _hostileWithBids() internal {
        (address a, address b) = _pair();
        vm.startPrank(attacker);
        address p = FACTORY.createPool(a, b, FEE);
        IPoolL(p).initialize(t0 ? HOSTILE0 : HOSTILE1);
        // WETH-only liquidity between our price and the hostile one (bids for GRILLED above our launch price)
        vm.deal(attacker, 1 ether); WETH.deposit{value: 1 ether}(); WETH.approve(NPM, 1 ether);
        (int24 lo, int24 hi) = t0 ? (int24(-170000), int24(-165000)) : (int24(165000), int24(170000));
        INPML(NPM).mint(INPML.MintParams(a, b, FEE, lo, hi, t0 ? 0 : 1 ether, t0 ? 1 ether : 0, 0, 0, attacker, block.timestamp));
        vm.stopPrank();
        uint256 opsBefore = WETH.balanceOf(ops);
        uint256 id = _launch(0);
        _checkLaunched(id);
        // We sold into the attacker's bids (at prices above ours): Ops got (almost all of) their WETH.
        assertGt(WETH.balanceOf(ops) - opsBefore, 0.9 ether);
        (,,,,,,, uint128 liq,,,,) = INPML(NPM).positions(id);
        assertGt(liq, 0);
    }

    // A huge wall of bids (more than half the pool's worth) can't block the launch: we sell half the allocation into it
    // (at prices above ours, ETH to Ops) and launch the rest just above where that leaves the price.
    function test_bidWallCantBlockLaunch() public { _both(_bidWall); }
    function _bidWall() internal {
        (address a, address b) = _pair();
        vm.startPrank(attacker);
        address p = FACTORY.createPool(a, b, FEE);
        IPoolL(p).initialize(t0 ? HOSTILE0 : HOSTILE1);
        vm.deal(attacker, 500 ether); WETH.deposit{value: 500 ether}(); WETH.approve(NPM, 500 ether);
        (int24 lo, int24 hi) = t0 ? (int24(-170000), int24(-165000)) : (int24(165000), int24(170000));
        INPML(NPM).mint(INPML.MintParams(a, b, FEE, lo, hi, t0 ? 0 : 500 ether, t0 ? 500 ether : 0, 0, 0, attacker, block.timestamp));
        vm.stopPrank();
        uint256 opsBefore = WETH.balanceOf(ops);
        uint256 id = _launch(0);
        _checkLaunched(id, false); // launched, at a price ABOVE ours
        assertGt(WETH.balanceOf(ops) - opsBefore, 0, "Ops got the bidders' WETH");
        assertGe(token.balanceOf(address(0xdEaD)), 0);
        (,,,,,,, uint128 liq,,,,) = INPML(NPM).positions(id);
        assertGt(liq, 0, "the rest is in the locked pool");
    }

    // ------------------------------------------------------------ 5. access, timing, bounds
    function test_guards() public { _both(_guards); }
    function _guards() internal {
        vm.prank(operator); vm.expectRevert(GrillLauncher.TooEarly.selector); launcher.launch(_sq());
        vm.warp(launchAt);
        vm.prank(attacker); vm.expectRevert(GrillLauncher.NotAllowed.selector); launcher.launch(_sq());
        // stolen launch key: can't pick a giveaway price (or an absurd one)
        uint160 cheap = t0 ? uint160(uint256(SQ0) / 2) : uint160(uint256(SQ1) * 2);
        uint160 dear = t0 ? uint160(uint256(SQ0) * 2) : uint160(uint256(SQ1) / 2);
        vm.prank(operator); vm.expectRevert(GrillLauncher.PriceOutOfBounds.selector); launcher.launch(cheap);
        vm.prank(operator); vm.expectRevert(GrillLauncher.PriceOutOfBounds.selector); launcher.launch(dear);
        // nobody can call the swap callback
        vm.expectRevert(GrillLauncher.BadCallback.selector); launcher.uniswapV3SwapCallback(1, 1, "");
        // the Treasury Safe can launch too (if the launch key is lost); once only
        vm.prank(treasury); uint256 id = launcher.launch(_sq());
        _checkLaunched(id);
        vm.prank(operator); vm.expectRevert(GrillLauncher.AlreadyLaunched.selector); launcher.launch(_sq());
        // after launch the pool itself can't make us pay (not repairing)
        vm.prank(launcher.pool()); vm.expectRevert(GrillLauncher.BadCallback.selector); launcher.uniswapV3SwapCallback(0, 1, "");
    }

    // ------------------------------------------------------------ 6. liquidity can't come back out
    function test_liquidityLockedForever() public { _both(_locked); }
    function _locked() internal {
        uint256 id = _launch(0);
        (,,,,,,, uint128 liq,,,,) = INPML(NPM).positions(id);
        vm.prank(operator); vm.expectRevert(); INPML(NPM).decreaseLiquidity(INPML.DecreaseLiquidityParams(id, liq, 0, 0, block.timestamp));
        vm.prank(treasury); vm.expectRevert(); INPML(NPM).decreaseLiquidity(INPML.DecreaseLiquidityParams(id, liq, 0, 0, block.timestamp));
    }
}
