# $GRILLED: Audit #4 (independent blind review)
**Date:** November 27, 2026 · **Type:** independent AI review (Grok 4.7, run in Cursor), verified by the project team · **Network:** Base · **Status: published**

**Why a fourth audit:** the first three audits were run by us, with our own tools and red-team briefs, so they could share our
blind spots. For this one a different AI model family reviewed the code **blind**: a copy of the repository with all earlier
audit reports, findings and history removed, no list of where to look, and a neutral instruction to find ways to steal or
lock funds, inflate rewards, cheat scores or payouts, take over roles, break the launch, or make the code contradict the docs.
It could run tests and write proofs only in its own folder; it changed no existing file (checked with `git diff`).

**Scope:** the whole repository: contracts (`Grilled`, `GrillPantry`, `TeamVesting`, `LpFeeLocker`, `GrillLauncher`,
`GrillGenesis`), the launch script, payday, the game server, sign-in, database migrations and docs.

**How we handled it:** every finding was checked against the real code; proofs were re-run by us. Severity below is ours
where it differs from the reviewer's (theirs in brackets).

## Summary
- **Nothing new in the contracts.** The reviewer independently confirmed: one fixed mint, no withdraw path from the Pantry,
  claims capped by the released schedule, liquidity locked, the one-transaction launch all-or-nothing.
- **One problem is worse than Audit #3 described (A4-01).** A farm of bots across many unlinked wallets can take most of a
  day's tips, not just get around the cap a little. Payday now stops for a person before that can be paid.
- **One of our Audit #3 claims was only half true (A4-04).** The ban check failed closed at sign-in but still failed open on
  every later request if the database errored. Fixed, and the Audit #3 report is corrected.
- **A documentation error (A4-06):** the release does not shrink "forever"; it stops after 20 years. Wording fixed.
- **Open:** a leaked poster key can freeze new paydays (no theft) (A4-02); the Safes share signers (A4-03, same as RT3-L-2).

## Findings
| ID | Severity | Area | Finding | Status |
|---|---|---|---|---|
| A4-01 | High [Critical] | Bots + payday | A bot that plans shifts from the seed, spread over 11+ wallets that payday doesn't link, can take ~all of a day's tips and the week's event prizes | **Partly fixed:** payday stops for a person (see below); stricter automatic holds being calibrated on real play |
| A4-02 | Medium | Keys | A leaked poster key can keep replacing the payout list under review, so new paydays never go live | Acknowledged: no theft possible; alert delivery and a hardware poster key planned |
| A4-03 | Medium | Keys | The guardian isn't independent of the owner while both Safes share signers | Open (same as RT3-L-2) |
| A4-04 | Low | Server | Ban, session, daily-shift and repeat-offender checks let a shift through if the database read failed | **Fixed** (fail closed) |
| A4-05 | Low | Holding bonus | After selling part of a balance, the holding bonus could be kept for up to 5 minutes | Fix scheduled before it can matter (needs a full week of holding, so Dec 6 at the earliest) |
| A4-06 | Info | Docs | "Shrinks forever": the release actually stops after 1,040 weeks (20 years), leaving ~0.55% locked for good | **Fixed** (/docs, rules, llms.txt) |

### A4-01: bot farms across unlinked wallets (High)
The Pantry contract is not at risk: nobody can take more than the schedule has released. The risk is to honest players'
share. The reviewer showed that a script which plans a shift from its seed can stay under every automatic check and earn
about twice an average shift, and that the 10% daily cap is per wallet or linked group: with 11 or more wallets that payday
doesn't link (different funders, no funding found, or a funder behind more than 10 players, which payday treated as an
exchange), the farm takes nearly the whole day. We re-ran the proof and confirmed it.

**Fixed now (payday, before the first mainnet payday on Dec 6):**
- Payday **stops before posting** if, on any day, the top 5 wallets or groups, or wallets with no funding found, take more
  than 40% of the day's tips. A person checks those shifts and wallets, links or holds them, and only then posts.
- A funder behind more than 10 players is **no longer skipped silently**: payday stops until a person has looked at it.
- Both are covered by new payday rehearsal tests (23/23 pass).

**Still open:** stricter automatic holds on shifts that look planned, tuned on real human play after launch. Details of the
bot checks are deliberately left out of this report.

### A4-02: a leaked poster key can freeze new paydays (Medium)
`propose` replaces a list still under review and restarts its 48-hour window. A stolen poster key could keep doing that,
so no new list ever goes live. It can't steal: a list that has finished review goes live before any replacement (the
contract activates it first), every replacement gets a full 48-hour review the guardian can veto, and payouts stay capped
by the schedule. Players can still claim everything from lists already live. We are not changing the contract two days
before launch; the response is operational: alerts on every proposal, the guardian's veto, and rotating the poster.

### A4-04: fail-open reads (Low, fixed)
If the database errored, the per-request session check returned the wallet as signed in, and the shift-count and
repeat-offender counts were read as zero. Now: the session check treats the request as signed out (the cookie stays, the next
request retries), and a shift whose counts can't be read waits for review instead of paying.

## Checked by the reviewer, no issue found
Token (one mint, no owner, no fees or blacklist) · the 850M / 50M / 100M split and the all-or-nothing launch · Pantry claims
(pay the account, never the caller; capped by the list total and the schedule; reentrancy-guarded; no withdraw, upgrade,
pause or renounce; role changes timelocked and cancellable) · release math across week boundaries and daylight saving ·
payday bookkeeping (balances only grow, saved data must rebuild the on-chain root, weeks in order once) · launcher bounds and
hostile pre-created pools · LP lock · vesting · launch-script checks · SIWE sign-in and single-use nonces · server-side replay
of every shift · database row-level security · arcade scores kept out of payouts.

## Could not check
The reviewer couldn't run the Foundry suites (dependencies weren't installed in its copy) and didn't run the formal tools;
those are covered by Audits #1–3 (66 unit tests, 17 fork tests, Medusa, Echidna, Halmos, Certora, Gambit). It also didn't
query live services (BotID, Turnstile, the Safes on chain, the production database).
