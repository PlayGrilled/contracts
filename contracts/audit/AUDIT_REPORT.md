# $GRILLED contracts: security audit report
**Date:** November 21–22, 2026 · **Type:** self-audit by the project team (not a paid audit firm) · **Network:** Base

**Scope:** `Grilled.sol` (token), `GrillPantry.sol` (mining payouts), `LpFeeLocker.sol` (liquidity lock), `TeamVesting.sol` (team tokens),
the launch script `scripts/deploy-pantry.mjs`, and the off-chain payout path (shift replay, mining, settlement, sign-in).
Contract source audited: commit `e953473` (byte-identical in every later commit).

## Summary
- **No vulnerability was found in the contracts that could move funds, mint tokens, pay more than the schedule, or remove liquidity.**
- The audit found and fixed **two launch-script problems** (found by the Base mainnet fork test), **one process mistake**
  (a mutation-testing mutant committed to git, never deployed), and **two game-integrity issues** in the off-chain server.
- Everything that matters is enforced on chain:

| Promise | Enforced by | Verified by |
|---|---|---|
| Fixed supply of 1B; nobody can mint | `Grilled`: OpenZeppelin ERC-20, mint only in the constructor, no owner | Unit tests, fork test |
| The Pantry only pays players; nobody can withdraw it | `claim` is the only function that moves tokens, and it always pays the account in the proof | Certora, Medusa, Echidna, invariants |
| Payouts never exceed the published release schedule | `propose` rejects totals above `releasedAt(now)`; `claim` is capped at the active root's total | Invariants (10k calls), Medusa (8,646 claims), Echidna, Certora, Halmos |
| The schedule can't be changed | All schedule settings are `immutable` | Fuzz test that the constructor stores every setting |
| Every payout list is public and can be vetoed | Review window; guardian veto only inside it | Unit tests |
| Role changes are announced 48h ahead | `queueConfig` → 48h → `executeConfig` | Unit tests, Certora |
| Liquidity can never be pulled | `LpFeeLocker` has no function that removes liquidity or moves a position; fees go only to a fixed address | Fork test on real Uniswap, Certora |
| Team tokens vest over 12 months | OpenZeppelin `VestingWallet` | Unit test |

## Methodology and results (8 layers + fork + review)
| # | Layer | Tool | Result |
|---|---|---|---|
| 1 | Static analysis | Slither 0.11.6 | 0 High / 0 Medium. One precision improvement made (`releasedAt` partial week); the rest were known false positives (time-based logic, sentinel checks) |
| 2 | Unit tests | Foundry 1.10 | **40 passing**: schedule, propose/veto/activate, cumulative claims, bad proofs, over-total roots, deploy-early start, ownership handover and renounce, timelock, events, reentrancy attack with a hook token (blocked), vesting |
| 3 | Fuzz + invariants | Foundry | 4 invariants × 200 runs × 50 calls (claims ≤ released, claims ≤ active total, token conservation, per-user accounting), with ~2,500 successful claims per run (checked, not vacuous) |
| 4 | Parallel fuzzing | Medusa 1.5 | 5/5 properties held for 5 minutes: **6,655 activated payout lists, 8,646 successful claims** |
| 5 | Symbolic proofs | Halmos 0.3.3 | Proven for all inputs: release ≤ supply; nothing before start; never drops across week boundaries; exact first-week amount. **Known timeout:** "never drops within a week" (nonlinear arithmetic; same solver limit as our previous audits). Covered by a hand proof (within a week the release is `fixed + R·rate·seconds / constant`, non-decreasing in `seconds`) and by fuzzing over 20 years |
| 6 | Formal verification | Certora Prover 8.20 | **LpFeeLocker: 2/2 rules verified** for every function (positions stay locked forever; the fee recipient can never change). **GrillPantry: 6/7 rules verified** for every function: payouts never exceed the active list's total; a list under review never declares less than the active one; only `claim` can move tokens out (all 9 state-changing functions); nobody's claimed amount ever decreases; roles change only through the 48h timelock; only the poster can propose. The 7th rule (a claim moves exactly what it records) can't be checked by Certora: its pointer analysis fails on OpenZeppelin's `SafeERC20._safeTransfer` assembly (reported in the prover log). The same property is covered by the conservation and per-user-accounting invariants, Medusa, Echidna and a fuzzed unit test. Spec gaps found along the way (a contract can't start a transaction; the Pantry never approves anyone; ERC-20 balances never exceed total supply) were added as assumptions; one real edge became GRL-06 |
| 7 | Mutation testing | Gambit | **209 / 209 mutants killed** (197 Pantry, 12 lock): every deliberate bug made a test fail |
| 8 | Property fuzzing | Echidna 2.3 | 5/5 properties held over 100,000 sequences |
| + | Base mainnet fork | Foundry + real Uniswap v3 | 4/4: launch set, buy and sell, fee collection to Ops, liquidity can't be removed, pool starts at our price |
| + | Security review | Independent review pass | 1 High (process), 2 Medium (game integrity), all fixed; see findings |

## Findings
| ID | Severity | Title | Status |
|---|---|---|---|
| GRL-01 | High (process) | A mutation-testing mutant was committed to git | **Fixed + guarded** |
| GRL-02 | Medium | Pool start price could land on the edge of the token-only range | **Fixed** |
| GRL-03 | Low | Rounding dust left in the deployer wallet after adding liquidity | **Fixed** |
| GRL-04 | Medium | Seed-shopping: preview a shift's seed, abandon bad ones, submit late | **Fixed** |
| GRL-05 | Medium | Bot detection could be dodged; accuracy-only shifts paid automatically | **Fixed** |
| GRL-06 | Info | A payout listed to the Pantry's own address would stay locked forever | **Guarded off-chain** |
| GRL-07 | Info | One wallet's tokens can be passed around to give several wallets a high tier | Acknowledged |
| GRL-08 | Low | `releasedAt` divided before multiplying in the partial week | **Fixed** |

**GRL-01 (High, process). Mutant committed.** During mutation testing, deliberately broken versions of `GrillPantry.sol` are swapped
into the source folder. A commit made while the run was in progress picked one up: `steadyBps` hard-wired to `1` (0.01% per
week after the launch weeks instead of 1%). It was caught by the security review the same day. **Nothing was ever deployed from it.**
Fix: restored the audited source; the mutation runner now works in a throwaway copy; the deploy script refuses source that
differs from git or contains mutation markers, rebuilds from scratch, and reads back every Pantry setting after deploying; a new
fuzz test checks the constructor stores every setting.

**GRL-02 (Medium). Pool start on the range edge.** The pool is created at a start price just outside the token-only range so the
position holds only $GRILLED. Depending on how the token's address sorts against WETH, rounding of the start price could land it on
(or inside) the range edge, which would make adding liquidity require ETH and fail on launch day. Found by the fork test.
Fix: the pool starts 100 ticks clear of the edge; the script checks the pool's tick before adding liquidity.

**GRL-03 (Low). Rounding dust.** Uniswap's mint left a few wei of $GRILLED in the deployer wallet. Fix: the script burns it, so the
deployer holds exactly zero.

**GRL-04 (Medium, off-chain). Seed-shopping.** A ranked shift's seed is sent to the browser at the start, and the game is
deterministic, so a bot could preview a shift, abandon bad seeds, and sit on a good one to solve offline. Fix: one open ranked
shift per wallet (a new start abandons the previous one); every ranked start counts toward the daily tip limit; a shift must be
submitted within 2 minutes of ending; cups only count shifts inside the daily limit.

**GRL-05 (Medium, off-chain). Bot detection.** The detector is public, so its timing signals can be imitated, and a shift with
only the "very accurate" signal was released automatically. Fix: shifts that look unusually accurate are held for review until calibrated on real play; the automated-browser check runs at both the
start and the end of a shift. Multi-wallet farming remains the main economic risk of play-to-mine; payouts can be reviewed
before each root is posted, and the 48-hour window allows a veto.

**GRL-06 (Info). Self-payout.** Found by Certora: if a payout list ever included the Pantry's own address, that amount would be
counted as claimed but never leave the contract. Only the poster can propose lists, and the server never includes protocol
addresses (now explicitly excluded in settlement).

**GRL-07 (Info). Shared tier.** The tier is read at the start and end of a shift; tokens could be passed between wallets to give
several wallets a high tier in turn. Limited impact (score multiplier, extra full-rate shifts). A later fix can read the minimum
balance during the shift from transfer logs.

**GRL-08 (Low). Precision.** `releasedAt` divided before multiplying in the partial week, losing a little precision. Fixed (multiply first).

## Known limits (read this)
- **This is a self-audit.** It uses the same tools professional auditors use, but it was done by the team. We publish everything so
  anyone can check it.
- **Scores and mining are computed off chain.** Every ranked shift is replayed on the server from its seed and taps; every payout
  list is published with its full data and can be rebuilt; the contract enforces the schedule cap regardless. But which shifts
  count is decided by the server, so bot detection is ongoing work, not a solved problem.
- **The release schedule's "within a week" monotonicity** is proven by hand and fuzzing, not by the symbolic prover (solver timeout).
- **Launch sniping:** the pool holds only $GRILLED at a $50k starting value, so the first buyers move the price a lot. That's a
  property of the launch design, not a bug.

## Reproduce
All commands are in `contracts/audit/AUDIT_RUNBOOK.md`.
