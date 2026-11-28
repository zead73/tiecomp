#!/bin/bash
# Builds tiecomp_<version>_<arch>.deb into dist/. Run it on a Debian / Ubuntu system that has
#   sudo apt install fpc lcl-utils lcl-qt5 libqt5pas-dev libx11-dev libxcomposite-dev libxdamage-dev libxext-dev libxfixes-dev libgl-dev dpkg-dev
# or let packaging/docker-deb.sh do all of that in a Debian container.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
cd "$ROOT"
./build.sh main >/dev/null
VERSION=$(out/tiecomp --version | awk '{print $2}')
ARCH=$(dpkg --print-architecture)
PKG="tiecomp_${VERSION}_${ARCH}"
T="$ROOT/dist/$PKG"
rm -rf "$T"
install -d "$T/DEBIAN" "$T/usr/bin" "$T/usr/share/doc/tiecomp" "$T/usr/share/applications"
install -m 0755 -s out/tiecomp out/tcpanel "$T/usr/bin/"
install -m 0755 tools-session/tiecomp-session "$T/usr/bin/"
install -m 0644 README.md rules.conf.example "$T/usr/share/doc/tiecomp/"
install -m 0644 "$HERE/deb/copyright" "$T/usr/share/doc/tiecomp/copyright"
install -m 0644 "$HERE/tcpanel.desktop" "$T/usr/share/applications/tcpanel.desktop"
gzip -9n "$T/usr/share/doc/tiecomp/README.md"
SIZE=$(du -sk "$T/usr" | cut -f1)
sed -e "s/@VERSION@/$VERSION/" -e "s/@ARCH@/$ARCH/" -e "s/@SIZE@/$SIZE/" "$HERE/deb/control.in" > "$T/DEBIAN/control"
dpkg-deb --root-owner-group --build "$T" "$ROOT/dist/$PKG.deb" >/dev/null
rm -rf "$T"
echo "$ROOT/dist/$PKG.deb"
