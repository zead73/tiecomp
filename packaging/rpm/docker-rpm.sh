#!/bin/bash
# Builds tiecomp-<version>-1.<dist>.x86_64.rpm into dist/ inside a container (needs docker). Default image is AlmaLinux 9
# (fpc, lazarus and qt5pas come from EPEL): its glibc is old enough that the package also installs on newer releases.
#   packaging/rpm/docker-rpm.sh [image]       e.g. fedora:latest
# The source tarball comes from `git archive` of the checked-out commit, so commit your changes first.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$(dirname "$HERE")")"
IMG="${1:-almalinux:9}"
cd "$ROOT"
VERSION=$(sed -n "s/^  Version = '\(.*\)';/\1/p" src/tiecomp.pas)
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
git archive --format=tar.gz --prefix="tiecomp-$VERSION/" -o "$W/tiecomp-$VERSION.tar.gz" HEAD
sed "s/@VERSION@/$VERSION/g" "$HERE/tiecomp.spec.in" > "$W/tiecomp.spec"
mkdir -p "$W/out"
docker run --rm -v "$W:/w" "$IMG" bash -c '
  set -e
  trap "chown -R '"$(id -u):$(id -g)"' /w" EXIT
  dnf -y -q install epel-release >/dev/null 2>&1 || true
  PKGS="rpm-build fpc lazarus qt5pas-devel glibc-devel libX11-devel libXcomposite-devel libXdamage-devel libXext-devel libXfixes-devel libglvnd-devel"
  dnf -y -q --enablerepo=crb --enablerepo=epel install $PKGS >/dev/null 2>&1 || dnf -y -q install $PKGS >/dev/null
  mkdir -p /root/rpmbuild/SOURCES
  cp /w/tiecomp-*.tar.gz /root/rpmbuild/SOURCES/
  rpmbuild -bb /w/tiecomp.spec >/w/out/rpmbuild.log 2>&1 || { tail -n 30 /w/out/rpmbuild.log; exit 1; }
  cp /root/rpmbuild/RPMS/*/tiecomp-*.rpm /w/out/'
mkdir -p "$ROOT/dist"
cp "$W"/out/*.rpm "$ROOT/dist/"
ls "$ROOT"/dist/*.rpm
