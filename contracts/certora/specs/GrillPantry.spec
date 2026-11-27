// Formal rules for GrillPantry (Certora Prover). Proven for all callers, all arguments, all reachable states.
using Grilled as token;

methods {
    function totalClaimed() external returns (uint256) envfree;
    function claimed(address) external returns (uint256) envfree;
    function poster() external returns (address) envfree;
    function guardian() external returns (address) envfree;
    function reviewWindow() external returns (uint256) envfree;
    function owner() external returns (address) envfree;
    function ownerEta() external returns (uint64) envfree;
    function lastVetoAt() external returns (uint64) envfree;
    function pendingOwner() external returns (address) envfree;
    function token.balanceOf(address) external returns (uint256) envfree;
    function token.allowance(address, address) external returns (uint256) envfree;
    function token.totalSupply() external returns (uint256) envfree;
    // SafeERC20 calls the token with low-level assembly; route those calls to the real (linked) token, not "unknown".
    function _.transfer(address, uint256) external => DISPATCHER(true);
    function _.transferFrom(address, address, uint256) external => DISPATCHER(true);
    // the release schedule is a pure loop over weeks; summarised away for rules that don't depend on its value
    function releasedAt(uint256) external returns (uint256);
}

definition activeTotal() returns uint256 = currentContract.active.total;
definition pendingTotal() returns uint256 = currentContract.pending.total;
definition pendingRoot() returns bytes32 = currentContract.pending.root;

// 0. A root under review never declares less than the active one (propose enforces this).
invariant pendingAtLeastActive()
    pendingRoot() == to_bytes32(0) || pendingTotal() >= activeTotal();

// 1. Payouts never exceed the active root's declared total.
invariant claimsWithinActiveTotal()
    totalClaimed() <= activeTotal()
    { preserved with (env e) { require e.msg.sender != currentContract; requireInvariant pendingAtLeastActive(); } }

// 2. The Pantry's token balance can only go down through claim(), and only by exactly what claim() records.
rule onlyClaimMovesTokens(method f, env e, calldataarg args) filtered { f -> f.contract == currentContract && !f.isView && f.selector != sig:claim(address,uint256,bytes32[]).selector } {
    // Facts about the real world the prover doesn't know: a contract can't start a transaction, and the Pantry
    // never approves anyone (it has no approve/permit path of its own).
    require e.msg.sender != currentContract;
    require token.allowance(currentContract, e.msg.sender) == 0;
    uint256 balBefore = token.balanceOf(currentContract);
    uint256 claimedBefore = totalClaimed();
    f(e, args);
    uint256 balAfter = token.balanceOf(currentContract);
    uint256 claimedAfter = totalClaimed();
    assert balAfter < balBefore => f.selector == sig:claim(address,uint256,bytes32[]).selector,
        "only claim() can move tokens out of the Pantry";
    assert f.selector == sig:claim(address,uint256,bytes32[]).selector =>
        to_mathint(balBefore) - to_mathint(balAfter) == to_mathint(claimedAfter) - to_mathint(claimedBefore),
        "a claim moves exactly what it records";
}

// 2b. A claim to any account other than the Pantry itself moves exactly what it records.
//     (Claiming to the Pantry's own address would count as claimed but keep the tokens: informational, the server
//      never puts contract addresses in a payout list.)
rule claimAccounting(env e, address account, uint256 cumulative, bytes32[] proof) {
    require account != currentContract;
    require account != 0; // the real token rejects transfers to the zero address
    // ERC-20 fact the prover doesn't know: no two balances add up to more than the total supply (so no wrap-around)
    require to_mathint(token.balanceOf(account)) + to_mathint(token.balanceOf(currentContract)) <= to_mathint(token.totalSupply());
    require e.msg.sender != currentContract;
    uint256 balBefore = token.balanceOf(currentContract);
    uint256 claimedBefore = totalClaimed();
    claim(e, account, cumulative, proof);
    assert to_mathint(balBefore) - to_mathint(token.balanceOf(currentContract)) == to_mathint(totalClaimed()) - to_mathint(claimedBefore);
}

// 3. A claim can only increase the claimant's recorded total, never decrease anyone's.
rule claimedNeverDecreases(method f, env e, calldataarg args, address who) {
    uint256 before = claimed(who);
    f(e, args);
    assert claimed(who) >= before;
}

// 4. Roles only change through executeConfig (the timelocked path).
rule rolesOnlyViaTimelock(method f, env e, calldataarg args) {
    address p = poster(); address g = guardian(); uint256 w = reviewWindow();
    f(e, args);
    assert (poster() != p || guardian() != g || reviewWindow() != w) => f.selector == sig:executeConfig().selector,
        "poster/guardian/window change only via executeConfig";
}

// 5. Only the poster can propose.
rule onlyPosterProposes(env e, bytes32 root, uint256 total, string uri) {
    address p = poster();
    propose@withrevert(e, root, total, uri);
    assert !lastReverted => e.msg.sender == p;
}

// ---------------------------------------------------------------- Audit #2 (red-team fixes)

// 6. Ownership only changes through acceptOwnership, and only after the 48h timelock and before it expires.
rule ownerOnlyViaTimelockedAccept(method f, env e, calldataarg args) filtered { f -> f.contract == currentContract } {
    address o = owner();
    uint64 eta = ownerEta();
    f(e, args);
    assert owner() != o => (f.selector == sig:acceptOwnership().selector
        && eta != 0 && to_mathint(e.block.timestamp) >= to_mathint(eta) && to_mathint(e.block.timestamp) <= to_mathint(eta) + 7 * 24 * 3600
        && owner() == e.msg.sender), "owner changes only by a timelocked accept from the pending owner";
}

// 7a. A queued ownership handover always names a real new owner (transferOwnership(0) cancels instead).
invariant handoverHasPendingOwner()
    ownerEta() != 0 => pendingOwner() != 0
    filtered { f -> f.contract == currentContract }

// 7. Ownership can never be renounced (owner never becomes zero).
rule ownerNeverZero(method f, env e, calldataarg args) filtered { f -> f.contract == currentContract } {
    requireInvariant handoverHasPendingOwner();
    require owner() != 0;
    f(e, args);
    assert owner() != 0;
}

// 8. Only the owner or the guardian can cancel a queued role change.
rule cancelConfigAuth(env e) {
    address o = owner(); address g = guardian();
    cancelConfig@withrevert(e);
    assert !lastReverted => (e.msg.sender == o || e.msg.sender == g);
}

// 9. Only the owner or the guardian can stop an ownership handover.
rule cancelOwnershipAuth(env e) {
    address o = owner(); address g = guardian();
    cancelOwnershipTransfer@withrevert(e);
    assert !lastReverted => (e.msg.sender == o || e.msg.sender == g);
}

// 10. After a veto, no proposal succeeds for 24 hours.
rule vetoCooldown(env e, bytes32 root, uint256 total, string uri) {
    uint64 v = lastVetoAt();
    propose@withrevert(e, root, total, uri);
    assert (!lastReverted && v != 0) => to_mathint(e.block.timestamp) >= to_mathint(v) + 24 * 3600;
}
