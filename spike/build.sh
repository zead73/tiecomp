#!/bin/sh
set -e
cd "$(dirname "$0")"
mkdir -p out
for p in tcspike tcclient; do
  fpc -O2 -FEout -FUout "$p.pas"
done
