#!/bin/sh
# Builds tiecomp and its test client into out/
set -e
cd "$(dirname "$0")"
mkdir -p out/units
fpc -O2 -Fusrc -FEout -FUout/units src/tiecomp.pas
[ -f tests/tctest.pas ] && fpc -O2 -FEout -FUout/units tests/tctest.pas
