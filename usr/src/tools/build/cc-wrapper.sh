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
# compile <limit in seconds> <name>: one compile of $dir/<name>.c through
# sccache. Sets rc (124: the limit ended it) and took (whole seconds).
compile() {
    t0=$(date +%s)
    /usr/bin/timeout "$1" "$s" "$cc" -m64 -O2 -c "$dir/$2.c" -o "$dir/$2.o" > "$dir/$2.log" 2>&1
    rc=$?
    took=$(($(date +%s) - t0))
}
# Every refusal says which rule fired, with the exit status and the time,
# because the logs in $dir are gone with a CI guest.
# Not --start-server: it fails when a server runs already.
printf 'int cc_wrapper_start(void) { return 0; }\n' > "$dir/start.c"
compile 30 start
started=$took
if [ "$rc" = 124 ]; then
    fail "rule 'server start': the first compile through sccache ran into the 30 s limit"
elif [ "$rc" != 0 ]; then
    fail "rule 'server start': the first compile through sccache exited $rc after ${took}s"
fi
begin=$(date +%s)
for i in 1 2 3 4 5; do
    printf 'int cc_wrapper_probe%s(void) { return %s; }\n' "$i" "$i" > "$dir/probe$i.c"
    compile 10 "probe$i"
    if [ "$rc" = 124 ]; then
        fail "rule 'probe compile': probe compile $i of 5 through sccache ran into the 10 s limit"
    elif [ "$rc" != 0 ]; then
        fail "rule 'probe compile': probe compile $i of 5 through sccache exited $rc after ${took}s"
    fi
    [ -s "$dir/probe$i.o" ] || fail "rule 'probe compile': probe compile $i of 5 through sccache left no object"
    elapsed=$(($(date +%s) - begin))
    [ "$elapsed" -le 2 ] || fail "rule 'five within 2 s': $i probe compile(s) through sccache took ${elapsed}s"
done
echo "cc-wrapper: sccache answers (first compile ${started}s, five probe compiles ${elapsed}s); compiling through it" >&2
printf '%s' "$s"
