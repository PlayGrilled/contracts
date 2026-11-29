# $GRILLED contracts

Smart contracts for **$GRILLED**, a free grilled-cheese arcade game on Base where playing mines the token.
Play: https://www.grilledcheese.fun · Rules: https://www.grilledcheese.fun/rules · Docs: https://www.grilledcheese.fun/docs

| Contract | What it does |
|---|---|
| `Grilled.sol` | The token: 1,000,000,000 GRILLED, fixed supply, plain OpenZeppelin ERC-20 + permit. No owner, no mint, no tax, no pause |
| `GrillPantry.sol` | Holds 850M for players. Releases 0.5% of what's left per week, continuously; nobody can release more. Payouts are Merkle roots of cumulative earnings with a 48-hour public review window and a guardian veto |
| `TeamVesting.sol` | 50M team tokens, 12 months from launch, nothing for the first 90 days |
| `LpFeeLocker.sol` | Holds the Uniswap v3 liquidity position forever; only the trading fees can be collected (to the Ops Safe) |
| `GrillLauncher.sol` | Creates the 1% GRILLED/WETH pool at the planned price, adds the token-only position and locks it, in one call |
| `GrillGenesis.sol` | The whole launch in ONE transaction: creates the token at an address nobody can predict (CREATE2, secret salt), the four contracts above, funds them and launches the pool. All or nothing |

**Addresses:** created by the launch transaction on Sun Nov 29 2026, 6:00 pm PT (Base), and published on
https://www.grilledcheese.fun/docs right after. Anything claiming to be $GRILLED before then is fake.

## Audits
Three self-audits by the team plus an independent blind review (no paid firm yet), all published in [`contracts/audit/`](contracts/audit/):
[Audit #1](contracts/audit/AUDIT_REPORT.md) · [Audit #2 (red team)](contracts/audit/AUDIT_2_REPORT.md) ·
[Audit #3 (re-audit + red team)](contracts/audit/AUDIT_3_REPORT.md) · [Audit #4 (independent blind review)](contracts/audit/AUDIT_4_REPORT.md) · [How to rerun every layer](contracts/audit/AUDIT_RUNBOOK.md).
Tools: Slither, Foundry (unit, fuzz, invariants), Medusa, Halmos, Certora, Gambit mutation testing, Echidna, Base mainnet fork tests.

## Build and test
```sh
npm ci                     # OpenZeppelin 5.6.1
cd contracts && forge test # 66 tests
BASE_RPC=https://mainnet.base.org forge test --match-path "test/fork/*"   # real Uniswap on a Base fork
```

## Talk to us
Questions about the contracts: [Discussions](https://github.com/PlayGrilled/contracts/discussions). Game bugs and ideas: [PlayGrilled/kitchen](https://github.com/PlayGrilled/kitchen). Security issues: please report
privately (see [SECURITY.md](SECURITY.md)), never in a public issue. X: [@PlayGrilled](https://x.com/PlayGrilled) ·
Farcaster: [playgrilled](https://farcaster.xyz/playgrilled) · Telegram: [channel](https://t.me/PlayGrilled) and
[Break Room chat](https://t.me/PlayGrilledBreakRoom).

It's a meme coin for a game: no promised value.
