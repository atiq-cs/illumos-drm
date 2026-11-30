# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 The illumos-drm authors
# Source from the workspace root before invoking /usr/bin/dmake.
CODEMGR_WS=${CODEMGR_WS:-$(pwd)}
ROOT=${ROOT:-$CODEMGR_WS/proto/root_i386}
DMAKE_MAX_JOBS=${DMAKE_MAX_JOBS:-2}
CARGO_BUILD_JOBS=${CARGO_BUILD_JOBS:-2}
CC=${CC:-gcc}
LD=${LD:-/usr/bin/ld}
CARGO=${CARGO:-cargo}
RUST_TOOLCHAIN=${RUST_TOOLCHAIN:-nightly-2026-04-16}
case $RUST_TOOLCHAIN in
system) RUSTFLAGS='-C symbol-mangling-version=v0 -C force-frame-pointers=yes' ;;
*) RUSTFLAGS=${RUSTFLAGS-} ;;
esac
export RUSTFLAGS
CARGO_FLAGS=${CARGO_FLAGS:---locked}
CTFCONVERT=${CTFCONVERT:-/opt/onbld/bin/i386/ctfconvert}
SYSINC=${SYSINC:-/usr/include}
DDI_MAPFILE=${DDI_MAPFILE:-$CODEMGR_WS/target/ddi.mapfile}
CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-$CODEMGR_WS/target}
PKGREPO=${PKGREPO:-$CODEMGR_WS/packages/i386/nightly/repo.redist}
# Empty/unset PKG_SERIAL preserves the manifests' versions (serial 0 today).
# Set a decimal serial to version the eight driver-set packages and in-stack
# dependencies (amdgpu-firmware keeps its own version).
# PKG_PUBLISHER selects both their publisher and the repository's prefix.
PKG_SERIAL=${PKG_SERIAL-}
PKG_PUBLISHER=${PKG_PUBLISHER:-illumos-drm}
# The kernel C compiles go through a compiler cache only when asked.
# CC_WRAPPER=auto uses sccache if it is on PATH and answers a probe in time
# (usr/src/tools/build/cc-wrapper.sh), else plain $CC. Any other value is
# taken as the wrapper itself. The CI does not set it: with its remote
# store the cache was slower than compiling. Unset or empty: plain $CC, as
# sccache's server and its port are shared by everyone on a machine.
# Linking never uses it.
CC_WRAPPER=${CC_WRAPPER-}
if [ "$CC_WRAPPER" = auto ]; then
    CC_WRAPPER=$(CODEMGR_WS=$CODEMGR_WS CC=$CC sh "$CODEMGR_WS/usr/src/tools/build/cc-wrapper.sh")
fi
if [ -n "$CC_WRAPPER" ]; then
    # A server that fails mid-build makes the client compile locally.
    SCCACHE_IGNORE_SERVER_IO_ERROR=1
    export SCCACHE_IGNORE_SERVER_IO_ERROR
fi
export CODEMGR_WS ROOT DMAKE_MAX_JOBS CARGO_BUILD_JOBS CC CC_WRAPPER LD CARGO
export RUST_TOOLCHAIN CARGO_FLAGS CTFCONVERT SYSINC DDI_MAPFILE
export CARGO_TARGET_DIR PKGREPO PKG_SERIAL PKG_PUBLISHER
LC_ALL=C
export LC_ALL
