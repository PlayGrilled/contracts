// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";

/// @title GrillPantry: $GRILLED mined through gameplay
/// @notice Holds the mineable supply and pays it out to players.
///  - The release schedule is fixed at deploy (immutable): each week releases `launchBps` of what's left for the first
///    `launchWeeks` weeks, then `steadyBps` of what's left per week, accrued linearly within each week.
///  - The game server ("poster") publishes a Merkle root of every player's CUMULATIVE earnings. The total can never exceed
///    what the schedule has released so far.
///  - Each root waits a review window; the guardian can veto it during that window. Then it becomes active.
///  - Anyone can claim for any account (tokens always go to that account). Each account receives only the difference between
///    its cumulative total and what it already claimed.
///  - Nobody can withdraw the pantry. There is no upgrade path and no pause.
///  - Role changes AND ownership handovers wait behind a 48h timelock, expire if not executed within 7 days, and can be
///    cancelled by the owner or the guardian. Ownership can't be renounced.
///  - After a veto, the poster must wait 24h before proposing again (a stolen poster key can't force an hourly veto race).
contract GrillPantry is ReentrancyGuard, Ownable2Step {
    using SafeERC20 for IERC20;

    uint256 public constant TIMELOCK = 48 hours;
    uint256 public constant MAX_WEEKS = 1040; // schedule horizon (20 years); release stops growing after it
    uint256 public constant MIN_WINDOW = 1 hours;
    uint256 public constant MAX_WINDOW = 14 days;
    uint256 public constant GRACE = 7 days;            // a queued change must be executed within this long after its eta
    uint256 public constant VETO_COOLDOWN = 24 hours;  // wait after a veto before the next proposal

    IERC20 public immutable token;
    uint256 public immutable start;          // unix time week 0 begins
    uint256 public immutable pantrySupply;   // tokens the schedule releases from (must be funded before claims)
    uint256 public immutable launchBps;      // e.g. 200 = 2% of remaining per week
    uint256 public immutable launchWeeks;    // e.g. 4
    uint256 public immutable steadyBps;      // e.g. 100 = 1% of remaining per week

    address public poster;
    address public guardian;
    uint256 public reviewWindow;

    struct Root {
        bytes32 root;
        uint256 total;     // sum of all cumulative earnings in this root
        uint64 readyAt;    // when it can become active
        uint64 epoch;      // settlement number, for the public data trail
        string dataURI;    // where the full data (rebuildable from shift replays) is published
    }

    Root public pending;
    Root public active;
    uint64 public epochCount;
    uint256 public totalClaimed;
    mapping(address => uint256) public claimed;

    struct Config {
        address poster;
        address guardian;
        uint256 reviewWindow;
        uint64 eta;
    }

    Config public queued;
    uint64 public ownerEta;     // when the pending owner may accept (0 = no handover queued)
    uint64 public lastVetoAt;

    event Proposed(uint64 indexed epoch, bytes32 root, uint256 total, uint64 readyAt, string dataURI);
    event Vetoed(uint64 indexed epoch, bytes32 root, string reason);
    event Activated(uint64 indexed epoch, bytes32 root, uint256 total);
    event Claimed(address indexed account, uint256 amount, uint256 cumulative);
    event ConfigQueued(address poster, address guardian, uint256 reviewWindow, uint64 eta);
    event ConfigCancelled();
    event ConfigExecuted(address poster, address guardian, uint256 reviewWindow);
    event OwnershipTransferQueued(address indexed newOwner, uint64 eta);
    event OwnershipTransferCancelled();

    error NotPoster();
    error NotGuardian();
    error BadParams();
    error OverRelease(uint256 total, uint256 released);
    error TotalDecreased(uint256 total, uint256 previous);
    error NothingPending();
    error ReviewClosed();
    error NotReady();
    error BadProof();
    error NothingToClaim();
    error OverTotal();
    error TooEarly();
    error Expired();
    error NotOwnerOrGuardian();
    error CoolingDown(uint256 until);
    error NoRenounce();

    constructor(
        IERC20 token_,
        uint256 start_,
        uint256 pantrySupply_,
        uint256 launchBps_,
        uint256 launchWeeks_,
        uint256 steadyBps_,
        address owner_,
        address poster_,
        address guardian_,
        uint256 reviewWindow_
    ) Ownable(owner_) {
        if (address(token_) == address(0) || pantrySupply_ == 0 || launchBps_ > 10_000 || steadyBps_ > 10_000) revert BadParams();
        if (poster_ == address(0) || guardian_ == address(0)) revert BadParams();
        if (reviewWindow_ < MIN_WINDOW || reviewWindow_ > MAX_WINDOW) revert BadParams();
        token = token_;
        start = start_;
        pantrySupply = pantrySupply_;
        launchBps = launchBps_;
        launchWeeks = launchWeeks_;
        steadyBps = steadyBps_;
        poster = poster_;
        guardian = guardian_;
        reviewWindow = reviewWindow_;
    }

    // ------------------------------------------------------------------ schedule

    /// @notice Total tokens the schedule has released by time `t` (cumulative, never decreasing).
    function releasedAt(uint256 t) public view returns (uint256 rel) {
        if (t <= start) return 0;
        uint256 elapsed = t - start;
        uint256 weeks_ = elapsed / 1 weeks;
        uint256 frac = elapsed % 1 weeks;
        if (weeks_ >= MAX_WEEKS) { weeks_ = MAX_WEEKS; frac = 0; }
        uint256 remaining = pantrySupply;
        for (uint256 i = 0; i < weeks_; i++) {
            uint256 b = remaining * _bps(i) / 10_000;
            rel += b;
            remaining -= b;
        }
        // Multiply before dividing (max ~1e27 * 1e4 * 6e5, far below 2^256) so the partial week loses no precision.
        if (frac > 0) rel += remaining * _bps(weeks_) * frac / (10_000 * 1 weeks);
    }

    function released() external view returns (uint256) {
        return releasedAt(block.timestamp);
    }

    function _bps(uint256 week) private view returns (uint256) {
        return week < launchWeeks ? launchBps : steadyBps;
    }

    // ------------------------------------------------------------------ roots

    /// @notice Poster publishes a new root of cumulative earnings. Replaces any root still under review.
    function propose(bytes32 root, uint256 total, string calldata dataURI) external {
        if (msg.sender != poster) revert NotPoster();
        if (root == bytes32(0)) revert BadParams();
        if (lastVetoAt != 0 && block.timestamp < lastVetoAt + VETO_COOLDOWN) revert CoolingDown(lastVetoAt + VETO_COOLDOWN);
        _tryActivate();
        if (total < active.total) revert TotalDecreased(total, active.total);
        uint256 rel = releasedAt(block.timestamp);
        if (total > rel) revert OverRelease(total, rel);
        uint64 epoch = ++epochCount;
        uint64 readyAt = uint64(block.timestamp + reviewWindow);
        pending = Root(root, total, readyAt, epoch, dataURI);
        emit Proposed(epoch, root, total, readyAt, dataURI);
    }

    /// @notice Guardian rejects the root under review, with a public reason.
    function veto(string calldata reason) external {
        if (msg.sender != guardian) revert NotGuardian();
        if (pending.root == bytes32(0)) revert NothingPending();
        if (block.timestamp >= pending.readyAt) revert ReviewClosed();
        emit Vetoed(pending.epoch, pending.root, reason);
        delete pending;
        lastVetoAt = uint64(block.timestamp);
    }

    /// @notice Anyone can activate a root once its review window has passed.
    function activate() external {
        if (pending.root == bytes32(0)) revert NothingPending();
        if (block.timestamp < pending.readyAt) revert NotReady();
        _tryActivate();
    }

    function _tryActivate() private {
        if (pending.root != bytes32(0) && block.timestamp >= pending.readyAt) {
            active = pending;
            delete pending;
            emit Activated(active.epoch, active.root, active.total);
        }
    }

    // ------------------------------------------------------------------ claims

    /// @notice Pays `account` the difference between its cumulative earnings and what it already claimed.
    ///         Anyone may call (e.g. to push tokens to players); tokens always go to `account`.
    function claim(address account, uint256 cumulative, bytes32[] calldata proof) public nonReentrant returns (uint256 due) {
        _tryActivate();
        bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(account, cumulative))));
        if (!MerkleProof.verifyCalldata(proof, active.root, leaf)) revert BadProof();
        uint256 already = claimed[account];
        if (cumulative <= already) revert NothingToClaim();
        due = cumulative - already;
        if (totalClaimed + due > active.total) revert OverTotal();
        claimed[account] = cumulative;
        totalClaimed += due;
        token.safeTransfer(account, due);
        emit Claimed(account, due, cumulative);
    }

    // ------------------------------------------------------------------ roles (timelocked)

    function queueConfig(address poster_, address guardian_, uint256 reviewWindow_) external onlyOwner {
        if (poster_ == address(0) || guardian_ == address(0)) revert BadParams();
        if (reviewWindow_ < MIN_WINDOW || reviewWindow_ > MAX_WINDOW) revert BadParams();
        uint64 eta = uint64(block.timestamp + TIMELOCK);
        queued = Config(poster_, guardian_, reviewWindow_, eta);
        emit ConfigQueued(poster_, guardian_, reviewWindow_, eta);
    }

    /// @notice Owner or guardian can cancel a queued role change (a tricked or stolen owner can be stopped by the guardian).
    function cancelConfig() external {
        if (msg.sender != owner() && msg.sender != guardian) revert NotOwnerOrGuardian();
        delete queued;
        emit ConfigCancelled();
    }

    function executeConfig() external {
        Config memory c = queued;
        if (c.eta == 0) revert BadParams();
        if (block.timestamp < c.eta) revert TooEarly();
        if (block.timestamp > c.eta + GRACE) revert Expired();
        poster = c.poster;
        guardian = c.guardian;
        reviewWindow = c.reviewWindow;
        delete queued;
        emit ConfigExecuted(c.poster, c.guardian, c.reviewWindow);
    }

    // ------------------------------------------------------------------ ownership (timelocked, two-step, no renounce)

    /// @notice Starts a handover; the new owner can accept after the timelock (and within the grace period).
    ///         Passing address(0) cancels a pending handover.
    function transferOwnership(address newOwner) public override onlyOwner {
        super.transferOwnership(newOwner);
        if (newOwner == address(0)) { ownerEta = 0; emit OwnershipTransferCancelled(); return; }
        ownerEta = uint64(block.timestamp + TIMELOCK);
        emit OwnershipTransferQueued(newOwner, ownerEta);
    }

    function acceptOwnership() public override {
        if (ownerEta == 0) revert BadParams();
        if (block.timestamp < ownerEta) revert TooEarly();
        if (block.timestamp > ownerEta + GRACE) revert Expired();
        ownerEta = 0;
        super.acceptOwnership();
    }

    /// @notice The guardian (or owner) can stop a pending ownership handover before it's accepted.
    function cancelOwnershipTransfer() external {
        if (msg.sender != owner() && msg.sender != guardian) revert NotOwnerOrGuardian();
        ownerEta = 0;
        emit OwnershipTransferCancelled();
    }

    /// @notice Renouncing would freeze the roles forever (no way to replace a lost poster or guardian), so it's disabled.
    function renounceOwnership() public pure override {
        revert NoRenounce();
    }
}
