#!/bin/sh
# Builds tiecomp, its control panel (Lazarus) and the test client into out/
#   ./build.sh main   no test programs (what the distribution packages need)
set -e
cd "$(dirname "$0")"
mkdir -p out/units
fpc -O2 -Fusrc -FEout -FUout/units src/tiecomp.pas
if [ "${1:-}" != main ]; then
  fpc -O2 -FEout -FUout/units tests/tctest.pas
  fpc -O2 -Fusrc -FEout -FUout/units tests/tcanimtest.pas
fi
lazbuild -q --ws=qt5 panel/tcpanel.lpi
