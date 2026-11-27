// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {Grilled} from "../../src/Grilled.sol";
import {GrillPantry} from "../../src/GrillPantry.sol";
import {GrillGenesis} from "../../src/GrillGenesis.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

interface IFactoryG { function createPool(address, address, uint24) external returns (address); function getPool(address, address, uint24) external view returns (address); }
interface IPoolG { function initialize(uint160) external; function slot0() external view returns (uint160, int24, uint16, uint16, uint16, uint8, bool); }
interface INPMG {
    struct DecreaseLiquidityParams { uint256 tokenId; uint128 liquidity; uint256 amount0Min; uint256 amount1Min; uint256 deadline; }
    function ownerOf(uint256) external view returns (address);
    function positions(uint256) external view returns (uint96, address, address, address, uint24, int24, int24, uint128, uint256, uint256, uint128, uint128);
    function decreaseLiquidity(DecreaseLiquidityParams calldata) external payable returns (uint256, uint256);
}
interface IRouterG {
    struct ExactInputSingleParams { address tokenIn; address tokenOut; uint24 fee; address recipient; uint256 amountIn; uint256 amountOutMinimum; uint160 sqrtPriceLimitX96; }
    function exactInputSingle(ExactInputSingleParams calldata) external payable returns (uint256);
}

/// The all-in-one launch (Audit #3, RT3-L-1) on a fork of Base mainnet with the real Uniswap v3 contracts.
/// Runs only when BASE_RPC is set:  BASE_RPC=https://mainnet.base.org forge test --match-path test/fork/GenesisFork.t.sol
contract GenesisForkTest is Test {
    address constant NPM = 0x03a520b32C04BF3bEEf7BEb72E919cf822Ed34f1;
    IFactoryG constant FACTORY = IFactoryG(0x33128a8fC17869897dcE68Ed026d694621f6FDfD);
    IRouterG constant ROUTER = IRouterG(0x2626664c2603336E57B271c5C0b26F421741e481);
    address constant WETH = 0x4200000000000000000000000000000000000006;
    uint24 constant FEE = 10_000;
    uint256 constant BASE_TX_GAS_CAP = 16_777_216;
    uint160 constant SQ0 = 10232151002462279937556480;          // $50k FDV at ETH $3000, GRILLED is token0
    uint160 constant SQ1 = 613468442144187951059880577597440;   // same, GRILLED is token1

    address treasury = address(0x7EA5);
    address ops = address(0x0995);
    address poster = address(0x9057);
    address deployer = address(0xDE91);
    bool on;
    uint256 start;

    function setUp() public {
        string memory rpc = vm.envOr("BASE_RPC", string(""));
        if (bytes(rpc).length == 0) return;
        uint256 blk = vm.envOr("FORK_BLOCK", uint256(0));
        if (blk > 0) vm.createSelectFork(rpc, blk); else vm.createSelectFork(rpc);
        on = true;
        start = block.timestamp + 1 hours;
    }

    // ------------------------------------------------------------ helpers
    // The address the token will get: CREATE2 from the genesis contract (itself CREATE from the deployer).
    function _predict(bytes32 salt) internal view returns (address genesis, address token) {
        genesis = vm.computeCreateAddress(deployer, vm.getNonce(deployer));
        bytes32 h = keccak256(abi.encodePacked(type(Grilled).creationCode, abi.encode("Grilled", "GRILLED")));
        token = vm.computeCreate2Address(salt, h, genesis);
    }
    function _salt(bool want0) internal view returns (bytes32 salt, address token) {
        for (uint256 i = 1; ; i++) {
            salt = keccak256(abi.encode("secret", i));
            (, token) = _predict(salt);
            if ((token < WETH) == want0) return (salt, token);
        }
    }
    function _params(bool want0) internal view returns (GrillGenesis.Params memory p) {
        (bytes32 salt, address token) = _salt(want0);
        uint160 sq = want0 ? SQ0 : SQ1;
        p = GrillGenesis.Params({
            name: "Grilled", salt: salt, expectedToken: token, start: start, treasury: treasury, ops: ops, poster: poster,
            weth: WETH, npm: NPM, launchBps: 50, launchWeeks: 0, steadyBps: 50, reviewWindow: 48 hours,
            vestDuration: 365 days, vestCliff: 90 days,
            sqrtPriceX96: sq, minSqrtPrice: uint160(uint256(sq) * 70 / 100), maxSqrtPrice: uint160(uint256(sq) * 142 / 100)
        });
    }
    function _genesis(GrillGenesis.Params memory p) internal returns (GrillGenesis g, uint256 gasUsed) {
        vm.warp(start);
        vm.prank(deployer);
        uint256 g0 = gasleft();
        g = new GrillGenesis(p);
        gasUsed = g0 - gasleft();
    }

    // ------------------------------------------------------------ 1. the whole launch, both token orderings
    function test_genesis_bothOrderings() public {
        if (!on) return;
        for (uint256 k = 0; k < 2; k++) {
            uint256 snap = vm.snapshotState();
            bool want0 = k == 0;
            GrillGenesis.Params memory p = _params(want0);
            (GrillGenesis g, uint256 gasUsed) = _genesis(p);
            // Fits in one Base transaction with room to spare (intrinsic + calldata on top of execution).
            assertLt(gasUsed + 1_000_000, BASE_TX_GAS_CAP, "fits Base's per-transaction gas cap");
            emit log_named_uint("genesis execution gas", gasUsed);

            Grilled t = g.token();
            assertEq(address(t), p.expectedToken);
            assertEq(t.totalSupply(), 1_000_000_000 ether);
            assertEq(t.balanceOf(address(g.pantry())), 850_000_000 ether);
            assertEq(t.balanceOf(address(g.vesting())), 50_000_000 ether);
            assertEq(t.balanceOf(address(g)), 0, "genesis keeps nothing");
            assertEq(t.balanceOf(address(g.launcher())), 0, "launcher keeps nothing");
            assertEq(t.balanceOf(deployer), 0, "the launch wallet never holds GRILLED");

            GrillPantry pa = g.pantry();
            assertEq(address(pa.token()), address(t)); assertEq(pa.start(), start); assertEq(pa.pantrySupply(), 850_000_000 ether);
            assertEq(pa.launchBps(), 50); assertEq(pa.launchWeeks(), 0); assertEq(pa.steadyBps(), 50);
            assertEq(pa.owner(), treasury); assertEq(pa.poster(), poster); assertEq(pa.guardian(), ops); assertEq(pa.reviewWindow(), 48 hours);
            assertEq(pa.releasedAt(start + 1 weeks), 4_250_000 ether);
            assertEq(g.vesting().owner(), treasury); assertEq(g.vesting().start(), start); assertEq(g.vesting().duration(), 365 days);
            assertEq(g.vesting().cliff(), start + 90 days);
            assertEq(g.locker().feeRecipient(), ops);
            assertTrue(g.launcher().launched());

            // Pool at our price, position locked, liquidity can't be removed.
            address pool = FACTORY.getPool(address(t), WETH, FEE);
            assertEq(pool, g.pool());
            (uint160 cur,,,,,,) = IPoolG(pool).slot0();
            assertEq(cur, p.sqrtPriceX96);
            uint256 id = g.lpTokenId();
            assertEq(INPMG(NPM).ownerOf(id), address(g.locker()));
            (,,,,,,, uint128 liq,,,,) = INPMG(NPM).positions(id);
            assertGt(liq, 0);
            vm.prank(treasury); vm.expectRevert(); INPMG(NPM).decreaseLiquidity(INPMG.DecreaseLiquidityParams(id, liq, 0, 0, block.timestamp));

            // Trading works and fees reach Ops.
            vm.deal(address(0xC0FFEE), 1 ether); vm.prank(address(0xC0FFEE));
            uint256 got = ROUTER.exactInputSingle{value: 1 ether}(IRouterG.ExactInputSingleParams(WETH, address(t), FEE, address(0xC0FFEE), 1 ether, 0, 0));
            assertGt(got, 30_000_000 ether); assertLt(got, 45_000_000 ether);
            g.locker().collect(id);
            assertGt(IERC20(WETH).balanceOf(ops), 0);
            vm.revertToState(snap);
        }
    }

    // ------------------------------------------------------------ 2. guards: all-or-nothing
    function test_genesis_tooEarlyRevertsEverything() public {
        if (!on) return;
        GrillGenesis.Params memory p = _params(true);
        vm.warp(start - 1);
        vm.prank(deployer); vm.expectRevert(); new GrillGenesis(p);
        assertEq(p.expectedToken.code.length, 0, "nothing exists after a failed launch");
    }
    function test_genesis_wrongExpectedTokenReverts() public {
        if (!on) return;
        GrillGenesis.Params memory p = _params(true);
        p.expectedToken = address(0x1234);
        vm.warp(start);
        vm.prank(deployer); vm.expectRevert(GrillGenesis.WrongToken.selector); new GrillGenesis(p);
    }
    function test_genesis_priceOutsideBoundsReverts() public {
        if (!on) return;
        GrillGenesis.Params memory p = _params(true);
        p.sqrtPriceX96 = p.maxSqrtPrice + 1;
        vm.warp(start);
        vm.prank(deployer); vm.expectRevert(); new GrillGenesis(p);
    }

    // ------------------------------------------------------------ 3. the RT3-L-1 attack can't be aimed at us
    // An attacker who predicts the address the OLD way (plain CREATE from the public launch wallet) booby-traps that pool;
    // the real token lands elsewhere (CREATE2 with the secret salt), so the launch is untouched.
    function test_genesis_predictedAddressTrapMisses() public {
        if (!on) return;
        address guess = vm.computeCreateAddress(deployer, vm.getNonce(deployer)); // what an attacker could compute today
        (address a, address b) = guess < WETH ? (guess, WETH) : (WETH, guess);
        address trap = FACTORY.createPool(a, b, FEE);
        IPoolG(trap).initialize(guess < WETH ? SQ0 * 4 : SQ1 / 4);
        GrillGenesis.Params memory p = _params(true);
        (GrillGenesis g,) = _genesis(p);
        assertTrue(address(g.token()) != guess);
        assertTrue(g.pool() != trap);
        (uint160 cur,,,,,,) = IPoolG(g.pool()).slot0();
        assertEq(cur, p.sqrtPriceX96);
    }

    // Without the salt, the token address can't be found: a different salt gives a different token address.
    function test_genesis_saltDecidesAddress() public view {
        if (!on) return;
        (, address t1) = _predict(keccak256("a"));
        (, address t2) = _predict(keccak256("b"));
        assertTrue(t1 != t2);
    }
}
