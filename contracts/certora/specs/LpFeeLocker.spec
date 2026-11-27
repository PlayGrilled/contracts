// LpFeeLocker: liquidity positions can never leave; fees only go to the immutable fee recipient.
methods {
    function locked(uint256) external returns (bool) envfree;
    function feeRecipient() external returns (address) envfree;
}

// Once a position is locked it stays locked, whatever anyone calls.
rule lockedForever(method f, env e, calldataarg args, uint256 id) {
    require locked(id);
    f(e, args);
    assert locked(id);
}

// The fee recipient can never change.
rule recipientFixed(method f, env e, calldataarg args) {
    address r = feeRecipient();
    f(e, args);
    assert feeRecipient() == r;
}
