#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 The illumos-drm authors
# Check the operands of amdgpu-firmware.p5m under a root (the workspace
# before staging, the proto area before publishing) against the current
# usr/src/data/firmware/amdgpu/SOURCES. LICENSE.amdgpu must match in every
# case. Prints "absent" when nothing exists at any firmware path, "complete"
# when every firmware path is a regular file with its SHA-256, and fails
# naming the file otherwise. The second operand prefixes the messages.
set -eu
dir=${1:?usage: check-amdgpu-firmware.sh root [prefix]} p=${2:-check}
repo=${CODEMGR_WS:?}
fw=usr/src/data/firmware/amdgpu
lic=usr/src/data/firmware/LICENSE.amdgpu
die() { echo "$p: $*" >&2; exit 1; }
sha256() {
    if command -v digest >/dev/null 2>&1; then
        digest -a sha256 "$1"
    elif command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}
want=$(awk '$1 == "licence" {print $2}' "$repo/$fw/SOURCES")
[ -n "$want" ] || die "no licence line for $lic in $fw/SOURCES"
[ -f "$dir/$lic" ] && [ "$(sha256 "$dir/$lic")" = "$want" ] ||
    die "$lic does not match its SHA-256 in $fw/SOURCES"
list=$(awk '$1 == "file" && $2 ~ /^usr\/src\/data\/firmware\/amdgpu\// {print $2}' \
    "$repo/usr/src/pkg/manifests/amdgpu-firmware.p5m")
[ -n "$list" ] || die "amdgpu-firmware.p5m names no firmware"
present=0
for f in $list; do
    if [ -e "$dir/$f" ] || [ -L "$dir/$f" ]; then
        [ -f "$dir/$f" ] || die "amdgpu firmware $f is not a regular file"
        present=$((present + 1))
    fi
done
if [ "$present" = 0 ]; then
    echo absent
    exit 0
fi
for f in $list; do
    [ -f "$dir/$f" ] || die "missing amdgpu firmware $f"
    want=$(awk -v n="${f##*/}" '$1 == "firmware" {p = $3; sub(/^.*\//, "", p); if (p == n) print $2}' \
        "$repo/$fw/SOURCES")
    [ -n "$want" ] || die "no SHA-256 for amdgpu firmware $f in $fw/SOURCES"
    [ "$(sha256 "$dir/$f")" = "$want" ] ||
        die "amdgpu firmware $f does not match its SHA-256 in $fw/SOURCES"
done
echo complete
