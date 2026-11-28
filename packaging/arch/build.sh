#!/bin/bash
# Builds tiecomp-<version>-<rel>-x86_64.pkg.tar.zst into dist/. Run it on Arch Linux (needs base-devel, fpc, lazarus-qt5).
# The source tarball comes from `git archive` of the checked-out commit, so commit your changes first.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$(dirname "$HERE")")"
cd "$ROOT"
VERSION=$(sed -n "s/^  Version = '\(.*\)';/\1/p" src/tiecomp.pas)
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
git archive --format=tar.gz --prefix="tiecomp-$VERSION/" -o "$W/tiecomp-$VERSION.tar.gz" HEAD
sed "s/^pkgver=.*/pkgver=$VERSION/" "$HERE/PKGBUILD" > "$W/PKGBUILD"
(cd "$W" && PKGDEST="$W" makepkg -f --noconfirm >&2)
mkdir -p "$ROOT/dist"
cp "$W"/tiecomp-*.pkg.tar.zst "$ROOT/dist/"
ls "$ROOT"/dist/*.pkg.tar.zst
