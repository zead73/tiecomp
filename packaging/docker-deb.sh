#!/bin/bash
# Builds the .deb inside a Debian container (default debian:bookworm, so the package also runs on newer releases).
# Needs docker. The source comes from `git archive` of the checked-out commit, so commit your changes first.
#   packaging/docker-deb.sh [debian-image-tag]
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
IMG="debian:${1:-bookworm}"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
# build from a copy so root-owned build products never land in the working tree
mkdir -p "$WORK/src/dist"
git -C "$ROOT" archive HEAD | tar -x -C "$WORK/src"
docker run --rm -v "$WORK/src:/src" -e DEBIAN_FRONTEND=noninteractive "$IMG" bash -c '
  set -e
  trap "chown -R '"$(id -u):$(id -g)"' /src" EXIT
  apt-get update -qq >/dev/null
  apt-get install -y -qq fpc lcl-utils lcl-qt5 libqt5pas-dev libx11-dev libxcomposite-dev libxdamage-dev libxext-dev \
    libxfixes-dev libgl-dev dpkg-dev >/dev/null
  cd /src && packaging/build-deb.sh'
mkdir -p "$ROOT/dist"
cp "$WORK"/src/dist/*.deb "$ROOT/dist/"
ls -l "$ROOT"/dist/*.deb
