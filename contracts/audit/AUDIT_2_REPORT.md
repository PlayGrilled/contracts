# $GRILLED: Audit #2 (red team + re-audit)
**Date:** November 22, 2026 · **Type:** self-audit by the project team (not a paid audit firm) · **Network:** Base · **Status: published**

**Why a second audit:** before mainnet, four red-team agents attacked the whole project the way a hacker would: the contracts and
launch day, the game server and sign-in, the payout pipeline / keys / supply chain, and professional bot farming. Everything they
found is listed below with its fix. The changed contracts were then re-run through the full 8-layer stack.

**Scope:** `GrillPantry.sol` (changed), `TeamVesting.sol` (changed), **`GrillLauncher.sol` (new)**, `LpFeeLocker.sol`, `Grilled.sol`
(unchanged), the mainnet launch script `scripts/launch-mainnet.mjs` (new), the payday script, the game server and the site.

## Summary
- **No outsider can mint, steal from the Pantry, pull the liquidity, or forge a claim.** Every serious path needed one of the
  project's own keys, or happened on launch day itself. Both are now closed or guarded.
- **Contracts:** the guardian can now stop a hostile role or ownership change; ownership moves only through the 48h timelock and
  can't be renounced; queued changes expire; a veto forces a 24h pause before the next proposal; team vesting has a 3-month cliff.
- **Launch:** a new one-transaction launcher creates and locks the pool. Nobody can pre-create the pool to block or misprice the
  launch, and the liquidity tokens never sit in a hot wallet.
- **Game and payday:** bots that plan a shift from its seed are held for review; payday checks every balance against the chain.
- **Keys:** the owner is a 2-of-3 Safe (hardware signers), the guardian and fee receiver a second Safe, and the poster and launch
  wallets are dedicated, single-purpose keys.

## Results (8 layers + fork + red team)
| # | Layer | Result |
|---|---|---|
| 1 | Slither | 0 real High/Medium. Pantry flags are Audit #1's known false positives (time arithmetic, zero checks); launcher flags are deliberate (rounding ticks to Uniswap's grid; outcomes checked via pool state, not return values) |
| 2+3 | Foundry unit, fuzz, invariants | **48 passing** (incl. new tests for every fix); 4 invariants × 10,000 calls hold |
| 4 | Medusa | 5/5 properties, 1.3M calls, 0 failures |
| 5 | Halmos | 4 proven; the 2 "within a week" monotonicity checks time out as in Audit #1 (schedule math unchanged) |
| 6 | Certora | **Liquidity lock 2/2. Pantry 12/13** verified, including 6 new rules: owner changes only by a timelocked accept from the pending owner; the owner can never become zero; only owner or guardian can cancel a role change or a handover; no proposal within 24h of a veto; a queued handover always names a real owner. The 13th (`claimAccounting`) is the same Certora limit on OpenZeppelin's transfer code as Audit #1, covered by 4 fuzz engines |
| 7 | Gambit mutation | **396 / 396 killed** (Pantry 256, lock 12, launcher 128) |
| 8 | Echidna | 5/5 properties |
| + | Base mainnet fork | Launcher: 7 attack/launch scenarios × both token orderings. **Full rehearsal of the real mainnet script** on a Base fork with the real Safes: deploy, an attacker pre-creating our pool, launch repaired it in one transaction, 1 ETH buy = 37.0M $GRILLED, fees to Ops, week-1 release 4.25M (0.5% a week from day one; re-run 2026-11-26 after the rate change), nothing vests before the cliff, launch wallet ends with 0 $GRILLED |
| + | Red team | 4 agents; findings below |

The launcher has no Certora spec (it drives Uniswap's contracts, which the prover can't model well); it's covered by the fork
scenarios, mutation testing (128/128) and Slither.

## Findings
| ID | Severity | Area | Title | Status |
|---|---|---|---|---|
| GRL-09 | High | Launch | Deploy script would have set the Pantry start a week early (permanent) | **Fixed**: exact launch time, refused otherwise |
| GRL-10 | High | Contract | A stolen owner key could take over roles; the guardian couldn't stop it; ownership moved without the timelock | **Fixed**: guardian cancel, timelocked ownership, no renounce; owner = 2-of-3 Safe |
| GRL-11 | High | Launch | The 100M liquidity tokens would sit in a hot wallet for days | **Fixed**: held by the launcher, which can only launch |
| GRL-12 | Medium | Launch | Anyone could pre-create the pool to block or misprice the launch | **Fixed**: one-transaction launcher repairs it; can't be blocked; never starts cheaper than planned |
| GRL-13 | Medium | Launch | Sniping: the first buyers move a $50k token-only pool a lot | Acknowledged (launch design); no team buy at launch |
| GRL-14 | Medium | Contract/ops | A stolen poster key could force an hourly veto race (1h default window) | **Fixed**: 48h window, 24h pause after a veto, dedicated poster key |
| GRL-15 | Low | Contract | Lowering a claimed balance could lock out the last claimers | **Guarded**: payday refuses any balance that doesn't grow |
| GRL-16 | Low | Contract | Queued changes never expired; renounce left them executable | **Fixed** |
| GRL-17 | Low | Launch | Minting the position straight to the locker would lose its fees | **Fixed**: the launcher always locks via the safe path and checks it |
| GRL-18 | Low | Contract | Team vesting had no cliff and could be bricked by renouncing | **Fixed**: 3-month cliff from launch, no renounce |
| GRL-19 | Low | Launch | The testnet script gave every role to the deployer | **Fixed**: mainnet roles fixed to the Safes and checked on chain before deploy |
| GRL-20 | High | Game | A bot that plans a shift from its seed could mine at full rate and pass the automatic checks | **Mitigated**: such shifts are now held for review; hidden input signals; a human check at ranked start (Turnstile), plus BotID recorded for review. Ongoing work |
| GRL-21 | High | Payday | Payday trusted the database for previous balances | **Fixed**: rebuilt and checked against the on-chain root; every balance must grow by exactly that week's earnings |
| GRL-22 | High | Payday | A wrong week argument or a forced re-run could pay days twice | **Fixed**: week keys validated, strict order, redo only after an on-chain veto |
| GRL-23 | High | Payday | Vetoes weren't recorded, so the next payday could undo one | **Fixed**: statuses synced from the chain |
| GRL-24 | High | Payday | Testnet and mainnet would share one payouts table | **Fixed**: history is per Pantry |
| GRL-25 | High | Keys | Hot keys in local files; the deployer doubled as poster | **Fixed**: one key per role, no deployer fallback on mainnet; server secrets rotated (new session secret, new database key, old database keys disabled, stale local copy deleted) on Nov 22 |
| GRL-26 | Medium | Sign-in | Sign-in trusted a browser-controlled header for the site name | **Fixed** |
| GRL-27 | Medium | Game | Orders/tickets credited on withheld shifts; wallet-cluster checks unused at payday; a cup filter failed open | **Fixed** |
| GRL-28 | Medium | Game | Holding bonus could be pre-aged with a tiny early transfer | **Fixed**: counts from reaching Prep Cook |
| GRL-29 | Medium | Site | No clickjacking protection | **Fixed**: frame-ancestors none, HSTS, and more |
| GRL-30 | Medium | Payday | Database errors were ignored during payday | **Fixed**: payday stops on any error |
| GRL-31 | Low | Various | Spoofable IP header (arcade), concurrent shift starts, daylight-saving weeks, prize pots paying 100.01%, a tool folder in git | **Fixed** |
| GRL-32 | Info | Ops | Raffle inputs weren't public; DNS hardening; dependency hygiene | **Fixed** for inputs (tips, tickets and order points are published with every payday); DNS and dependencies on the owner checklist |
| GRL-33 | High | Payday | Anyone could link other players' wallets with zero-amount transfers so they shared one events cap | **Fixed**: only two-way, non-zero transfers link wallets; one-way sends are listed for a person |
| GRL-34 | High | Payday | A payday that saved but failed to post could not be retried | **Fixed** |
| GRL-35 | High | Game | A slowed-down or paused game was paid as normal play | **Fixed**: shifts well over their game time wait for review; leaving the screen pauses and hides the griddle |
| GRL-36 | Medium | Game | Anyone could reset a player's holding bonus with a zero-amount transfer | **Fixed** |
| GRL-37 | Medium | Game/Payday | Long transfer and shift lists were read incompletely or in no fixed order | **Fixed**: every row, stable order; too many rows is an error |
| GRL-38 | Medium | Payday | Next payday needed a manual step if nobody had claimed the last one | **Fixed** |
| GRL-39 | Medium | Game/Payday | The transfer record assumed 2-second blocks (Base moved to 0.2 s) | **Fixed**: lag measured in time |
| GRL-40 | Medium | Launch | A late site switch would have paid testnet-tier shifts in the first mainnet week | **Fixed**: testnet stops paying when the mainnet Pantry starts |
| GRL-41 | Medium | Raffle | Releasing a held shift after the week closed could change raffle tickets once the seed was known | **Fixed**: no tickets after the close. Late bans still change the draw and must be announced |
| GRL-42 | Medium | Game | Bots that react at human speed can pass the automatic checks | Acknowledged: limits, human check, review; person-level checks planned |
| GRL-43 | Low | Various | Test-token holding dates on mainnet; a tier-boundary rounding error; held shifts on the public board; released shifts still shown as under review; no way to ask for a review; long sign-ins | **Fixed** |
| GRL-07 | Info | Game | Tier sharing between wallets (Audit #1) | Acknowledged; Season 1 |

## Server follow-up (November 24–25, 2026)
A second pass on the server, payday and anti-cheat code (GRL-33 to GRL-43). **The contracts did not change.** It included a local rehearsal
of several paydays on a test chain (post, veto, redo, claims, a tampered database), 60 randomized hostile weeks, attacks on the game
API, database permission checks, and simulated bots. Not covered: wallets on real phones, and an outside review.

## Known limits (read this)
- **This is a self-audit.** Same tools as professional auditors, done by the team, published so anyone can check it.
- **Bot detection is never finished.** Scores are verified by replay and capped by the contract's schedule, but which shifts count
  is decided by the server. Details of the detectors are deliberately not published.
- **Launch sniping** is a property of a token-only pool at a $50k starting value.

## Reproduce
`contracts/audit/AUDIT_RUNBOOK.md` (all layers), `scripts/launch-mainnet.mjs --network fork` (full launch rehearsal).
