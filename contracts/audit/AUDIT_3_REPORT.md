# $GRILLED: Audit #3 (re-audit + red team with current research)
**Date:** November 26, 2026 · **Type:** self-audit by the project team (not a paid audit firm) · **Network:** Base · **Status: published**

**Why a third audit:** before mainnet, the release schedule was set to its final values (0.5% of what's left per week from
day one, no launch bump; 70% of each day to the tip pool from day one; a new 10% per-wallet daily tips cap). We re-ran the
full stack on the final code and settings, then sent four new red teams at the project, each briefed on attacks seen in 2026:
Base's per-transaction gas cap, Uniswap pool griefing, 2026 Next.js advisories, the 2026 npm package hijacks, EIP-7702
one-signature wallet takeovers, and AI agents playing browser games.

**Scope:** all contracts (`Grilled`, `GrillPantry`, `TeamVesting`, `LpFeeLocker`, `GrillLauncher`) plus the new
**`GrillGenesis`**, the mainnet launch script, the payday script, the game server, sign-in, the database and dependencies.

## Summary
- **One launch-blocking problem was found and fixed (RT3-L-1, Critical).** Anyone could create our Uniswap pool before
  launch and fill it with hundreds of dust positions; repairing it in the launch transaction would then need more gas than
  Base allows in one transaction (16,777,216), leaving the 100M liquidity tokens stuck. It cost an attacker about a dollar.
  **Fix:** the whole launch is now ONE transaction at 6 pm PT Sunday (`GrillGenesis`). The token is created at an address
  nobody can predict, together with the Pantry, vesting, fee locker and launcher, and the pool is created and locked in the
  same transaction. No pool can exist before ours. Measured on a Base mainnet fork with the cap enforced: **10.6M gas**.
- **No outsider can mint, steal from the Pantry, pull the liquidity, or forge a claim.** The contracts other than
  GrillGenesis are byte-for-byte the Audit #2 code; only their deploy settings changed.
- **Sign-in and sessions hardened:** only the standard wallet sign-in format (which wallets check against the site you're
  on), single-use sign-ins, and bans or revocations end sessions immediately.
- **Payday hardened:** a daylight-saving bug in The Big Wheel's 4-week seasons fixed (it would have shown up in March), two
  paydays can't overlap, payday refuses a hijacked poster wallet, and a daily watch flags any payout list we didn't post.
- **Dependencies: 0 npm audit warnings** (was 18).
- **Open (owner decisions, not code bugs):** bot farms that split into 10–20 unlinked wallets get around the per-wallet cap
  (RT3-B-1); the two Safes share signers (RT3-L-2).

## Results
| # | Layer | Result |
|---|---|---|
| 1 | Slither | Same flags as Audit #2 (triaged false positives: time arithmetic, Uniswap tick rounding). GrillGenesis: 1 informational note (event indexing) |
| 2+3 | Foundry unit, fuzz, invariants | **66 passing**, incl. the exact mainnet schedule (week 1 = 4.25M, ~23% after a year); 4 invariants × 10,000 calls hold |
| + | Base mainnet fork | **17 passing**: launcher scenarios × both token orderings, plus 6 new GrillGenesis tests (both orderings, all-or-nothing, too early, wrong address, price bounds, a pool trapped at the old predictable address is missed) |
| 4 | Medusa | 5/5 properties, 835K calls, 0 failures |
| 5 | Halmos | 4 proven; the same 2 "within a week" checks time out as in Audits #1–2 (schedule math unchanged) |
| 6 | Certora | Not re-run: the verified contracts are unchanged since Audit #2 (Pantry 12/13, lock 2/2). GrillGenesis is constructor-only and covered by the fork tests and mutation testing |
| 7 | Gambit mutation | **411 / 412 killed** (Pantry 256, lock 12, launcher 128, genesis 15/16). The one survivor disables a defensive "nothing left behind" check in GrillGenesis that can't trigger; the fork tests assert those balances directly |
| 8 | Echidna | 5/5 properties, 100K calls |
| + | Launch rehearsal | The real launch script on a Base mainnet fork with the 16.7M cap enforced: one transaction, every setting and balance read back, pool at our price, launch wallet ends with 0 $GRILLED |
| + | Payday | 60 random hostile weeks (budgets, both caps, bans, determinism) and the full payday rehearsal (20 checks incl. real claims) |
| + | Game server | Game API 17, attack scenarios 8, disputes 30, new sign-in/session tests 13, busy launch (200 players at once) 5: all pass |
| + | Dependencies | `npm audit`: **0** (patched x402 and uuid; zod 4 for the wallet libraries, wallet modal tested in Chrome); exact versions; Vercel installs with `npm ci` |
| + | Red team | 4 teams; findings below |

## Findings
| ID | Severity | Area | Title | Status |
|---|---|---|---|---|
| RT3-L-1 | Critical | Launch | A pre-created pool full of dust positions pushes `launch()` over Base's per-transaction gas cap; LP tokens stuck | **Fixed** (GrillGenesis: one transaction, unpredictable token address) |
| RT3-L-2 | Low | Keys | The Treasury and Ops Safes share signers, so the guardian isn't independent of the owner | Open (owner decision) |
| RT3-L-3 | Low | Launch script | "Clean source" check covered only `contracts/src` | **Fixed** (whole repo clean; OpenZeppelin version checked against the lockfile) |
| RT3-L-4 | Low | Launch script | A failure mid-deploy could leave tokens in the hot wallet | **Fixed** by design (one transaction: all or nothing) |
| RT3-L-5 | Info | Launch script | Launcher price bounds and token order weren't read back | **Fixed** |
| RT3-L-6 | Info | Keys | EIP-7702: a delegated launch/poster wallet isn't the plain wallet we think | **Fixed** (both are checked for code before use) |
| RT3-W-1 | Medium | Sign-in | A non-standard sign-in text was accepted, so wallets couldn't warn about phishing sites | **Fixed** (standard SIWE only; domain, URI, address, nonce and age checked) |
| RT3-W-2 | Medium | Sessions | Sessions couldn't be revoked; a banned wallet's session kept working | **Fixed** (ban or `session_ver` ends every session at once) |
| RT3-W-3 | Low | Sign-in | Ban check failed open if the database errored | **Fixed** at sign-in (fails closed). Correction: later requests still failed open; fixed in Audit #4 (A4-04) |
| RT3-W-4 | Low | Disputes | Parallel requests could beat the 3-a-week limit | **Fixed** (enforced in the database) |
| RT3-W-5 | Low | Sign-in | A sign-in nonce could be reused for 10 minutes | **Fixed** (single-use) |
| RT3-K-1 | Medium | Payday | Daylight saving shifted week numbers: one Big Wheel share unpaid in March, one paid twice in November | **Fixed** (DST-safe numbering; seasons built from week keys) |
| RT3-K-2 | Medium | Payday | A failed funder lookup counted as "no funder", silently weakening wallet linking | **Fixed** (a failed lookup stops a real payday) |
| RT3-K-3 | Medium | Payday | Two paydays at once could publish data that doesn't match the root | **Fixed** (chain and database re-checked right before posting, and verified after) |
| RT3-K-4 | Medium | Keys | Nothing watched what the poster key proposes | **Fixed** (poster checked for code; daily watch flags any list we didn't post). Alert delivery to be added |
| RT3-K-5 | Low | Keys | Hot keys sit in the same env file every script loads | Partly fixed (file permissions); moving to a hardware signer is recommended |
| RT3-K-6 | Low | Transparency | Published payday data couldn't re-check the cups | **Fixed** (filtered best/total scores and season totals published) |
| RT3-K-7 | Low | Payday | Reviews can still change after the raffle seed is known | Accepted: every review decision is public with its date on /reviews |
| RT3-K-8 | Low | Supply chain | Loose version ranges; no `npm ci` | **Fixed**. None of the 2026 hijacked packages are present |
| RT3-K-9 | Low | Site | No `script-src` in the content security policy | Open (planned) |
| RT3-B-1 | High | Economy | 10–20 unlinked wallets get around the 10% daily cap and the 25% events cap | Open (owner decision: e.g. unverified wallets share one cap, or caps grow with days played) |
| RT3-B-2 | High | Bots | A bot can plan a shift from its seed and score just under the review line (~2× an average human) | Known limit (Audit #2). Held down by the score ceiling and human review; more payday review signals planned |
| RT3-B-3 | Medium | Economy | Many wallets can sweep the cups; ties went to the "lowest" address | Ties **fixed** (earliest wins); cup design open (owner decision) |
| RT3-B-4 | Medium | Payday | One exchange or bridge funding many players grouped strangers under one cap | **Fixed** (funders behind more than 10 players aren't grouped; listed for review) |
| RT3-B-5 | Low | Game | Timing, pause and abandoned-shift abuse | No issue found |
| RT3-B-6 | Info | Review | Extra signals for payday review, from data already logged (details deliberately not published) | Recommendation: hold for review only when several appear together |

## Checked and clean
- **Next.js 16.4.6** includes every 2026 security fix. The app doesn't use the affected features anyway (no middleware or
  proxy, no image optimizer or `ImageResponse`, no `use cache`, no Server Actions).
- **Merkle claims:** leaves are double-hashed (no leaf/node collision); a veto keeps the old root claimable; claiming for
  someone always pays that account.
- **Gas at the cap:** every launch transaction measured; `releasedAt` at 20 years ≈ 465K gas; `claim` never loops.
- **Database:** row-level security on every table, no elevated functions, nothing in the browser holds a key.
- **Stored XSS:** dispute notes are never rendered on the site.
- **Git history:** no secrets ever committed.

## How the launch works now
At 6 pm PT on Sunday Nov 29 the launch wallet sends one transaction that deploys `GrillGenesis`. Its constructor creates the
token with `CREATE2` and a fresh random salt (so the address can't be known in advance), creates `GrillPantry`,
`TeamVesting`, `LpFeeLocker` and `GrillLauncher`, sends 850M / 50M / 100M, and calls `launch()`, which creates the 1% pool
at our price, adds the token-only position and locks it forever. If anything fails, nothing exists. The launch wallet never
holds $GRILLED. All addresses are published right after, and every contract is verified on Basescan and Sourcify.
