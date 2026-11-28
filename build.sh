#!/bin/sh
# Builds tiecomp, its control panel (Lazarus) and the test client into out/
set -e
cd "$(dirname "$0")"
mkdir -p out/units
fpc -O2 -Fusrc -FEout -FUout/units src/tiecomp.pas
fpc -O2 -FEout -FUout/units tests/tctest.pas
fpc -O2 -Fusrc -FEout -FUout/units tests/tcanimtest.pas
lazbuild -q --ws=qt5 panel/tcpanel.lpi
