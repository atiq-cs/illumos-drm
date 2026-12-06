#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 The illumos-drm authors
# Fetch the amdgpu firmware named in usr/src/data/firmware/amdgpu/SOURCES
# from linux-firmware at the commit recorded there, by hand and never from
# a build target. A file already present with the recorded SHA-256 is kept;
# a fetched file replaces it only after its SHA-256 matched. Anything at a
# destination that is not a regular file (directory, link) is refused.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
repo=${CODEMGR_WS:-$(cd "$here/../../../.." && pwd)}
dir=$repo/usr/src/data/firmware/amdgpu
base=${LINUX_FIRMWARE_URL:-https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain}
sha256() {
    if command -v digest >/dev/null 2>&1; then
        digest -a sha256 "$1"
    elif command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}
download() {
    if command -v curl >/dev/null 2>&1; then
        curl --fail --location --silent --show-error -o "$2" "$1"
    else
        wget -q -O "$2" "$1"
    fi
}
commit=$(awk '$1 == "commit" {print $2}' "$dir/SOURCES")
[ -n "$commit" ] || { echo "fetch: no commit in $dir/SOURCES" >&2; exit 1; }
list=$(awk '$1 == "firmware" {print $2 " " $3}' "$dir/SOURCES")
[ -n "$list" ] || { echo "fetch: no firmware in $dir/SOURCES" >&2; exit 1; }
status=0 tmp=
trap '[ -z "$tmp" ] || rm -f "$tmp"; exit 1' HUP INT TERM
while read -r want path; do
    f=$dir/${path##*/}
    if [ -L "$f" ] || { [ -e "$f" ] && [ ! -f "$f" ]; }; then
        echo "fetch: $f exists and is not a regular file; remove it first" >&2
        status=1
        continue
    fi
    if [ -f "$f" ] && [ "$(sha256 "$f")" = "$want" ]; then
        continue
    fi
    # mktemp creates the file exclusively; .gitignore covers a leftover.
    tmp=$(mktemp "$dir/.fetch.XXXXXX")
    if download "$base/$path?id=$commit" "$tmp" &&
        [ "$(sha256 "$tmp")" = "$want" ] && chmod 0444 "$tmp" && mv -f "$tmp" "$f"; then
        echo "fetch: $path"
    else
        rm -f "$tmp"
        echo "fetch: $path failed (download or SHA-256 $want)" >&2
        status=1
    fi
    tmp=
done <<EOF
$list
EOF
exit $status
