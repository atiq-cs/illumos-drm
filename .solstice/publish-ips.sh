#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 The illumos-drm authors
#
# Build the native illumos-drm IPS packages, assemble a .p5p archive, and
# publish it atomically to pkg-rs.openindiana.org/illumos-drm-test.
#
# Usage:
#   sh .solstice/publish-ips.sh               # check-env, build, upload
#   sh .solstice/publish-ips.sh --check-env   # validate secret & config only
#   sh .solstice/publish-ips.sh --build       # build, verify, assemble .p5p
#   sh .solstice/publish-ips.sh --upload      # publish assembled .p5p archive
#
# Intended for .forgejo/workflows/publish-ips.yml (runs-on: illumos, main push
# and workflow_dispatch only). Requires PKG6_PUBLISH_JWT for --check-env,
# --upload, and default full mode; --build does not read or require the secret.
set -eu

mode=all
if [ "$#" -gt 1 ]; then
    echo "usage: $0 [--check-env|--build|--upload]" >&2
    exit 2
fi
if [ "$#" -eq 1 ]; then
    case "$1" in
        --check-env|--build|--upload) mode=${1#--} ;;
        *) echo "usage: $0 [--check-env|--build|--upload]" >&2; exit 2 ;;
    esac
fi

PKG_PUBLISHER="${PKG_PUBLISHER:-illumos-drm-test}"
PKG6_PUBLISH_URL="${PKG6_PUBLISH_URL:-https://pkg-rs.openindiana.org/${PKG_PUBLISHER}/publish/0/archive}"
RUST_TOOLCHAIN="${RUST_TOOLCHAIN:-nightly-2026-04-16}"
PUBLISH_DIR="$PWD/packages/i386/publish"
ARCHIVE_META="$PUBLISH_DIR/archive.path"

case "$PKG_PUBLISHER" in
    ''|.*|-*|*[!A-Za-z0-9._-]*)
        echo "publish-ips: invalid PKG_PUBLISHER: $PKG_PUBLISHER" >&2
        exit 1
        ;;
esac

if [ -n "${PKG_SERIAL:-}" ]; then
    case "$PKG_SERIAL" in
        0?*|*[!0-9]*)
            echo "publish-ips: PKG_SERIAL must be non-zero-padded decimal digits: $PKG_SERIAL" >&2
            exit 1
            ;;
    esac
fi

# Capture and immediately clear PKG6_PUBLISH_JWT from the exported environment
# so no child process (rustup, dmake, cargo, check.sh, pkgrecv) inherits it.
jwt=""
if [ "$mode" != build ]; then
    if [ -z "${PKG6_PUBLISH_JWT:-}" ]; then
        echo "publish-ips: PKG6_PUBLISH_JWT is unset or empty; refusing to publish" >&2
        exit 1
    fi
    jwt=$PKG6_PUBLISH_JWT
    unset PKG6_PUBLISH_JWT
    case "$jwt" in
        *[!A-Za-z0-9._-]*)
            echo "publish-ips: PKG6_PUBLISH_JWT contains invalid characters (expected compact JWT)" >&2
            exit 1
            ;;
    esac
fi

tmp_rustup=""
tmp_resp=""
archive_part=""
cleanup() {
    [ -z "$tmp_rustup" ] || rm -f "$tmp_rustup"
    [ -z "$tmp_resp" ] || rm -f "$tmp_resp"
    [ -z "$archive_part" ] || rm -f "$archive_part"
}
trap cleanup EXIT HUP INT TERM

if [ "$mode" = check-env ]; then
    echo "publish-ips: credential and configuration valid (publisher=${PKG_PUBLISHER}, url=${PKG6_PUBLISH_URL})"
    exit 0
fi

export PATH="$HOME/.cargo/bin:/opt/onbld/bin/i386:$PATH"

do_build() {
    PKG_SERIAL="${PKG_SERIAL:-$(date -u +%Y%m%d%H%M%S)}"
    case "$PKG_SERIAL" in
        ''|0?*|*[!0-9]*)
            echo "publish-ips: invalid PKG_SERIAL: $PKG_SERIAL" >&2
            exit 1
            ;;
    esac

    for tool in dmake ctfconvert pkgrepo pkgmogrify pkgsend pkgrecv pkglint curl; do
        command -v "$tool" >/dev/null 2>&1 || {
            echo "publish-ips: required build/packaging tool missing: $tool" >&2
            exit 1
        }
    done

    if [ "$RUST_TOOLCHAIN" != system ]; then
        if ! command -v rustup >/dev/null 2>&1; then
            tmp_rustup=$(mktemp "${TMPDIR:-/tmp}/rustup-init.XXXXXX")
            curl -sSf --connect-timeout 30 --max-time 120 -o "$tmp_rustup" https://sh.rustup.rs
            sh "$tmp_rustup" -y --profile minimal \
                --default-toolchain "$RUST_TOOLCHAIN" --component rust-src --no-modify-path
            rm -f "$tmp_rustup"
            tmp_rustup=""
        fi
        if ! rustup toolchain list 2>/dev/null | grep -q "^${RUST_TOOLCHAIN}"; then
            rustup toolchain install "$RUST_TOOLCHAIN" --profile minimal --component rust-src
        elif ! rustup component list --installed --toolchain "$RUST_TOOLCHAIN" 2>/dev/null | grep -q '^rust-src'; then
            rustup component add --toolchain "$RUST_TOOLCHAIN" rust-src
        fi
    fi

    # System headers (target/sysinc): /usr/include plus OpenIndiana's libdrm uAPI
    # headers from gfx-drm when the runner image lacks developer/header-drm.
    mkdir -p target/sysinc
    for f in /usr/include/*; do
        ln -sfn "$f" target/sysinc/
    done
    if [ ! -f /usr/include/drm/drm.h ]; then
        rm -rf target/sysinc/drm
        mkdir -p target/sysinc/drm
        for h in drm.h drm_mode.h; do
            curl -sSf --connect-timeout 30 --max-time 120 -o "target/sysinc/drm/$h" \
                "https://raw.githubusercontent.com/OpenIndiana/gfx-drm/d109414c4f/usr/src/uts/common/drm/$h"
        done
    fi

    curl -sSf --connect-timeout 30 --max-time 120 -o target/ddi.mapfile \
        "https://raw.githubusercontent.com/illumos/illumos-gate/cda5b9a49f77a86a151a20cdde0e948a49b37160/usr/src/uts/common/mapfiles/ddi.mapfile"

    # Fetch and SHA-256 verify pinned amdgpu firmware so driver/graphics/amdgpu-firmware
    # is staged and published alongside the driver packages.
    sh usr/src/tools/build/fetch-amdgpu-firmware.sh

    cpus=$(/usr/sbin/psrinfo | grep -c on-line || :)
    if [ "${cpus:-0}" -lt 1 ]; then
        cpus=2
    fi
    gb=$(/usr/sbin/prtconf 2>/dev/null | awk '/^Memory size:/ {print int(($3 + 512) / 1024)}')
    : "${gb:=4}"
    rjobs=$((gb / 2))
    if [ "$rjobs" -gt "$cpus" ]; then
        rjobs=$cpus
    fi
    if [ "$rjobs" -lt 1 ]; then
        rjobs=1
    fi

    PKGREPO="${PKGREPO:-$PUBLISH_DIR/repo}"
    ARCHIVE="$PUBLISH_DIR/${PKG_PUBLISHER}-${PKG_SERIAL}.p5p"

    export SYSINC="$PWD/target/sysinc"
    export DDI_MAPFILE="$PWD/target/ddi.mapfile"
    export DMAKE_MAX_JOBS="$cpus"
    export CARGO_BUILD_JOBS="$rjobs"
    export SCCACHE_STARTUP_TIMEOUT=60
    export PKG_PUBLISHER PKG_SERIAL PKGREPO RUST_TOOLCHAIN

    echo "publish-ips: publisher=${PKG_PUBLISHER} serial=${PKG_SERIAL} cpus=${cpus} mem=${gb}GB dmake_jobs=${DMAKE_MAX_JOBS} cargo_jobs=${CARGO_BUILD_JOBS}"

    . usr/src/tools/build/ci-cache.sh
    . ./myenv.sh

    rm -rf "$PKGREPO" "${PKGREPO}.manifests" "$ARCHIVE" "$ARCHIVE_META"
    mkdir -p "$PUBLISH_DIR"

    /usr/bin/dmake setup
    /usr/bin/dmake install
    /usr/bin/dmake check
    /usr/bin/dmake lint
    /usr/bin/dmake package

    archive_part="${ARCHIVE}.part"
    rm -f "$archive_part"
    pkgrecv -s "$PKGREPO" -a -d "$archive_part" '*'
    if [ ! -s "$archive_part" ]; then
        echo "publish-ips: archive missing or empty: $archive_part" >&2
        exit 1
    fi
    mv -f "$archive_part" "$ARCHIVE"
    archive_part=""
    printf '%s\n' "$ARCHIVE" > "$ARCHIVE_META"

    if command -v digest >/dev/null 2>&1; then
        sha=$(digest -a sha256 "$ARCHIVE")
    elif command -v sha256sum >/dev/null 2>&1; then
        sha=$(sha256sum "$ARCHIVE" | awk '{print $1}')
    else
        sha="unknown"
    fi
    size=$(wc -c < "$ARCHIVE" | awk '{print $1}')
    echo "publish-ips: built ${ARCHIVE} (${size} bytes, sha256=${sha})"

    if command -v sccache >/dev/null 2>&1; then
        sccache --show-stats 2>/dev/null | grep -E '^(Compile requests|Cache hits|Cache misses|Cache errors|Cache read errors|Cache write errors|Non-cacheable calls|Average)' || true
    fi
}

do_upload() {
    command -v curl >/dev/null 2>&1 || {
        echo "publish-ips: required tool missing: curl" >&2
        exit 1
    }
    if [ -n "${ARCHIVE:-}" ]; then
        archive=$ARCHIVE
    elif [ -f "$ARCHIVE_META" ]; then
        archive=$(cat "$ARCHIVE_META")
    else
        echo "publish-ips: no assembled archive found (missing $ARCHIVE_META)" >&2
        exit 1
    fi
    if [ ! -s "$archive" ]; then
        echo "publish-ips: archive missing or empty: $archive" >&2
        exit 1
    fi

    tmp_resp=$(mktemp "${TMPDIR:-/tmp}/publish-ips-resp.XXXXXX")
    attempt=1
    max_attempts=3
    while [ "$attempt" -le "$max_attempts" ]; do
        echo "publish-ips: uploading ${archive} to ${PKG6_PUBLISH_URL} (attempt ${attempt}/${max_attempts})"
        http_code=""
        set +e
        http_code=$(printf 'header = "Authorization: Bearer %s"\n' "$jwt" | \
            curl --fail-with-body -sS --connect-timeout 30 --max-time 600 \
                --config - \
                -X POST \
                -H "Content-Type: application/octet-stream" \
                --data-binary "@${archive}" \
                -o "$tmp_resp" \
                -w '%{http_code}' \
                "${PKG6_PUBLISH_URL}")
        rc=$?
        set -e
        if [ -s "$tmp_resp" ]; then
            cat "$tmp_resp"
            printf '\n'
        fi
        if [ "$rc" -eq 0 ] && [ "$http_code" = 200 ]; then
            echo "publish-ips: publish succeeded (HTTP 200)"
            return 0
        fi
        if [ "$http_code" = 503 ] && [ "$attempt" -lt "$max_attempts" ]; then
            echo "publish-ips: depot busy (HTTP 503); retrying in 5s" >&2
            sleep 5
            attempt=$((attempt + 1))
            continue
        fi
        echo "publish-ips: upload failed (curl exit ${rc}, HTTP ${http_code:-none})" >&2
        return 1
    done
}

case "$mode" in
    build) do_build ;;
    upload) do_upload ;;
    all) do_build; do_upload ;;
esac
