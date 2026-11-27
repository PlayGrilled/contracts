# Audit runbook ($GRILLED contracts)
Working directory: `contracts/`. An 8-layer audit stack. Tools: Foundry 1.10, Slither 0.11.6, Medusa 1.5, Echidna 2.3,
Halmos 0.3.3, Certora CLI 8.20, Gambit.

| Layer | Command | Baseline (2026-11-21) |
|---|---|---|
| 1 Slither | `slither src/GrillPantry.sol --compile-force-framework solc --solc ~/.solc-select/artifacts/solc-0.8.28/solc-0.8.28 --solc-remaps "@openzeppelin/contracts/=$(cd .. && pwd)/node_modules/@openzeppelin/contracts/" --filter-paths node_modules` (repeat per file) | 0 High, 0 Medium (triaged) |
| 2+3 Foundry | `forge test` | 48 unit/fuzz + 4 invariants (10k calls); fork: `BASE_RPC=… forge test --match-path "test/fork/*"` (11 incl. the launcher) |
| Fork | `BASE_RPC=https://mainnet.base.org forge test --match-path "test/fork/*"` | 4/4 (skipped without `BASE_RPC`) |
| 4 Medusa | `FOUNDRY_DYNAMIC_TEST_LINKING=false medusa fuzz --config medusa.json --timeout 300` | 5/5 properties |
| 5 Halmos | `FOUNDRY_DYNAMIC_TEST_LINKING=false halmos --contract HalmosPantry --loop 8` | 4 proven, 2 known within-week timeouts |
| 6 Certora | `export CERTORAKEY=…; certoraRun certora/conf/GrillPantry.conf --disable_local_typechecking --wait_for_results all` (and `LpFeeLocker.conf`) | Lock 2/2; Pantry 12/13 (claimAccounting: Certora pointer-analysis limit on SafeERC20) |
| 7 Gambit | `gambit mutate -f contracts/src/GrillPantry.sol --solc <solc-0.8.28> --solc_remappings "@openzeppelin/contracts=node_modules/@openzeppelin/contracts" --contract GrillPantry -o contracts/gambit_out/GrillPantry` (from repo root; same for LpFeeLocker and GrillLauncher), then `BASE_RPC=https://mainnet.base.org FORK_BLOCK=<pinned> audit/run-mutants.sh` | 396/396 killed (Audit #2) |
| 8 Echidna | `FOUNDRY_DYNAMIC_TEST_LINKING=false echidna . --contract PantryProps --config echidna.yaml` | 5/5 properties |

## Gotchas
- **`FOUNDRY_DYNAMIC_TEST_LINKING=false`** for Halmos/Medusa/Echidna: Foundry 1.10's dynamic test linking rewrites `new X()` in tests
  into `deployCode`, which Halmos doesn't support.
- **Mutation runs:** `run-mutants.sh` works in a throwaway copy of the project. Never commit while a mutant could be in `src/`
  (a mutant was once committed by accident; see the report). The deploy script refuses dirty or mutated source.
- **After a mutation run, delete `cache/invariant`:** Foundry replays saved invariant failures first, and a failure saved against
  a mutant shows up as a confusing `runs: 0, assertion failed: 0 <= 0`.
- **Certora `rule_not_vacuous` "Violated" is good:** the sanity probe asserts false at the end of a rule; "violated" means the rule is reachable.
  Only main-rule violations matter: `grep -E "^Violated: " | grep -v rule_not_vacuous | grep -v invariant_not_trivial`.
- Certora needs Java ≥ 19 for local checks; use `--disable_local_typechecking`. The env var is `CERTORAKEY`.
- Aderyn: no macOS x86 binary in 0.6.8; needs Rust (`cargo`) to build.
