#!/bin/bash
# Builds the last tiecomp without the cube (commit 22891d1) as out/old/tiecomp,
# for the tests that pair or replace an earlier build. Does nothing if present.
cd "$(dirname "$0")/.." || exit 1
[ -x out/old/tiecomp ] && exit 0
mkdir -p out/old/src/units
git archive 22891d1 src | tar -x -C out/old/src &&
  fpc -O2 -Fuout/old/src/src -FEout/old -FUout/old/src/units out/old/src/src/tiecomp.pas >out/old/build.log 2>&1 ||
  { echo "could not build the earlier tiecomp, see out/old/build.log"; exit 1; }
