#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 The illumos-drm authors
# Print the compiler cache that the kernel C compiles go through, or
# nothing. myenv.sh runs this once when CC_WRAPPER=auto; its answer holds
# for the whole build.
#
# sccache is chosen only when it is on PATH and answers in time: a first
# compile through it, which starts the server if none runs (at most 30
# s), succeeds, and then five small compiles, each a lookup in the
# configured cache backend, finish within 2 seconds together (whole
# seconds, so at most about 0.6 s per compile). Otherwise (no sccache, a
# server that does not start, an unreachable or slow backend, a failed
# compile) this prints nothing and the build compiles with plain $CC, as
# without a cache. A server that is already running is used as it is.
set -u
cc=${CC:-gcc}
s=$(command -v sccache 2>/dev/null) || exit 0
case $s in /*) ;; *) exit 0 ;; esac
dir=${CODEMGR_WS:?}/target/cc-wrapper
fail() {
    echo "cc-wrapper: $*; compiling with plain $cc" >&2
    exit 0
}
mkdir -p "$dir" || fail "cannot create $dir"
# Not --start-server: it fails when a server runs already.
printf 'int cc_wrapper_start(void) { return 0; }\n' > "$dir/start.c"
/usr/bin/timeout 30 "$s" "$cc" -m64 -O2 -c "$dir/start.c" -o "$dir/start.o" \
    > "$dir/start.log" 2>&1 || fail "the sccache server did not start (see $dir/start.log)"
start=$(date +%s)
for i in 1 2 3 4 5; do
    printf 'int cc_wrapper_probe%s(void) { return %s; }\n' "$i" "$i" > "$dir/probe$i.c"
    /usr/bin/timeout 10 "$s" "$cc" -m64 -O2 -c "$dir/probe$i.c" -o "$dir/probe$i.o" \
        > "$dir/probe$i.log" 2>&1 || fail "a probe compile through sccache failed (see $dir/probe$i.log)"
    [ -s "$dir/probe$i.o" ] || fail "a probe compile through sccache left no object"
    elapsed=$(($(date +%s) - start))
    [ "$elapsed" -le 2 ] || fail "$i probe compile(s) through sccache took ${elapsed}s"
done
printf '%s' "$s"
