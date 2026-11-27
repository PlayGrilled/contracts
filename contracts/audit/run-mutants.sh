#!/bin/zsh
# Mutation testing: swap in each Gambit mutant, run the test suite (fast settings), record killed/survived.
# Runs in a THROWAWAY COPY of the project so the real src/ is never touched (a mutant was once committed by accident).
# Launcher mutants need the Base fork tests: set BASE_RPC (e.g. https://mainnet.base.org) and FORK_BLOCK (pinned, so RPC
# hiccups can't fake a "kill"); without BASE_RPC they're skipped.
#   audit/run-mutants.sh [Contract ...]      (default: GrillPantry LpFeeLocker GrillLauncher)
REAL="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)/contracts"; cp -R "$REAL" "$WORK"; ln -s "$REAL/../node_modules" "$(dirname "$WORK")/node_modules"
cd "$WORK"; rm -rf out cache
OUT="$REAL/audit/mutation-results.txt"; : > $OUT
export FOUNDRY_FUZZ_RUNS=200 FOUNDRY_INVARIANT_RUNS=40 FOUNDRY_INVARIANT_DEPTH=40
if (( $# )); then CONTRACTS=("$@"); else CONTRACTS=(GrillPantry LpFeeLocker GrillLauncher); fi
killed=0; survived=0
for c in $CONTRACTS; do
  cp src/$c.sol "$WORK/../orig-$c.sol"
  [ $c = GrillLauncher ] && [ -z "$BASE_RPC" ] && { echo "GrillLauncher needs BASE_RPC; skipped" | tee -a $OUT; continue; }
  for m in gambit_out/$c/mutants/*/contracts/src/$c.sol; do
    id=$(echo $m | sed -E 's#.*/mutants/([0-9]+)/.*#\1#')
    cp $m src/$c.sol
    # Pantry mutants: unit + fuzz + invariant tests. Locker/launcher mutants: also the Base fork tests (pin FORK_BLOCK).
    if [ $c = GrillPantry ]; then skip="test/(halmos|fork)/*"; else skip="test/halmos/*"; fi
    [ $c = GrillGenesis ] && [ -z "$BASE_RPC" ] && { echo "GrillGenesis needs BASE_RPC; skipped" | tee -a $OUT; break; }
    if forge test --no-match-path "$skip" -q >/dev/null 2>&1; then
      survived=$((survived+1)); echo "SURVIVED $c #$id: $(grep -m1 "^$id," gambit_out/$c/mutants.log)" >> $OUT
    else killed=$((killed+1)); fi
    cp "$WORK/../orig-$c.sol" src/$c.sol
  done
  echo "$c done: killed $killed / survived $survived so far" >> $OUT
done
echo "killed $killed / survived $survived" | tee -a $OUT
rm -rf "$(dirname "$WORK")"
