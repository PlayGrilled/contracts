// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Grilled} from "./Grilled.sol";
import {GrillPantry} from "./GrillPantry.sol";
import {TeamVesting} from "./TeamVesting.sol";
import {LpFeeLocker, INonfungiblePositionManager} from "./LpFeeLocker.sol";
import {GrillLauncher, ILaunchNPM} from "./GrillLauncher.sol";

/// @title GrillGenesis: the whole $GRILLED launch in ONE transaction (Audit #3, RT3-L-1)
/// @notice Everything happens in this constructor, so there is never a moment when the token exists without its pool:
///   1. the token is created at an address nobody can predict (CREATE2 with a salt that is only revealed by this
///      transaction), so nobody can create or booby-trap its Uniswap pool beforehand;
///   2. the Pantry, team vesting, fee locker and launcher are created for it;
///   3. 850M go to the Pantry, 50M to vesting, 100M to the launcher;
///   4. the launcher creates the pool at our price, adds the token-only position and locks it forever.
/// If any step fails, the whole transaction reverts and nothing exists. This contract keeps no tokens, has no
/// functions and no owner: after the constructor it only records the addresses it created.
contract GrillGenesis {
    using SafeERC20 for IERC20;

    uint256 public constant SUPPLY = 1_000_000_000 ether;
    uint256 public constant PANTRY_SUPPLY = 850_000_000 ether;
    uint256 public constant TEAM_SUPPLY = 50_000_000 ether;
    uint256 public constant LP_SUPPLY = 100_000_000 ether;

    struct Params {
        string name;            // "Grilled"
        bytes32 salt;           // secret until this transaction: makes the token address unpredictable
        address expectedToken;  // the address the launch script computed (it sets the price orientation and bounds)
        uint256 start;          // Pantry start = vesting start = earliest launch (Sun Nov 29 2026, 6 pm PT)
        address treasury;       // Pantry owner, vesting beneficiary, launcher's backup caller
        address ops;            // Pantry guardian, LP fee recipient, repair proceeds
        address poster;         // posts payout roots
        address weth;
        address npm;            // Uniswap v3 NonfungiblePositionManager
        uint256 launchBps; uint256 launchWeeks; uint256 steadyBps; uint256 reviewWindow;
        uint64 vestDuration; uint64 vestCliff;
        uint160 sqrtPriceX96; uint160 minSqrtPrice; uint160 maxSqrtPrice;
    }

    Grilled public immutable token;
    GrillPantry public immutable pantry;
    TeamVesting public immutable vesting;
    LpFeeLocker public immutable locker;
    GrillLauncher public immutable launcher;
    address public immutable pool;
    uint256 public immutable lpTokenId;

    event Genesis(address token, address pantry, address vesting, address locker, address launcher, address pool, uint256 lpTokenId);

    error WrongToken();
    error NotEmpty();

    constructor(Params memory p) {
        Grilled t = new Grilled{salt: p.salt}(p.name, "GRILLED");
        if (address(t) != p.expectedToken) revert WrongToken();

        GrillPantry pa = new GrillPantry(IERC20(address(t)), p.start, PANTRY_SUPPLY, p.launchBps, p.launchWeeks, p.steadyBps,
            p.treasury, p.poster, p.ops, p.reviewWindow);
        TeamVesting v = new TeamVesting(p.treasury, uint64(p.start), p.vestDuration, p.vestCliff);
        LpFeeLocker lk = new LpFeeLocker(INonfungiblePositionManager(p.npm), p.ops);
        GrillLauncher l = new GrillLauncher(IERC20(address(t)), p.weth, ILaunchNPM(p.npm), address(lk), address(this), p.treasury,
            p.ops, p.start, p.minSqrtPrice, p.maxSqrtPrice);

        IERC20(address(t)).safeTransfer(address(pa), PANTRY_SUPPLY);
        IERC20(address(t)).safeTransfer(address(v), TEAM_SUPPLY);
        IERC20(address(t)).safeTransfer(address(l), LP_SUPPLY);
        uint256 id = l.launch(p.sqrtPriceX96);
        if (t.balanceOf(address(this)) != 0 || t.balanceOf(address(l)) != 0) revert NotEmpty();

        token = t; pantry = pa; vesting = v; locker = lk; launcher = l; pool = l.pool(); lpTokenId = id;
        emit Genesis(address(t), address(pa), address(v), address(lk), address(l), l.pool(), id);
    }
}
