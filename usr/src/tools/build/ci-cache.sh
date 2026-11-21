# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 The illumos-drm authors
# Sourced from the workspace root by every CI step that compiles, before
# cargo or myenv.sh runs:
#
#	. usr/src/tools/build/ci-cache.sh && cargo check ...
#
# The runner sets RUSTC_WRAPPER in every step to a compiler cache with a
# remote store. Cargo calls that wrapper for every crate, and the wrapper
# fails when its server cannot start, so a store that does not answer
# fails the build instead of slowing it down. This makes cargo's own first
# call through the wrapper (the compiler's version), which starts the
# server if it is not running. If that fails, the step builds without the
# wrapper. The later steps of the job then skip the question: each step is
# a shell of its own, so the answer is kept in a file under target/.
#
# The C compiles do not go through this cache. With the runner's remote
# store, 548 kernel C files took 378 s at 99.6 % hits and 287 s compiled
# by plain $CC, both at four jobs (one run each). CC_WRAPPER=auto in
# myenv.sh remains for a cache with a local store.
#
# Only a failed start is handled; a cache that fails after it has started
# is not.

ci_cache_off=target/ci-cache-off

if [ -n "${RUSTC_WRAPPER:-}" ]; then
	if [ -f "$ci_cache_off" ]; then
		ci_cache_ok=no
	elif command -v timeout >/dev/null 2>&1; then
		# The wrapper gives up on its server after a time of its own;
		# this bounds whatever else it may wait for. Its output stays
		# out of the log: it can name the store.
		if timeout 120 "$RUSTC_WRAPPER" rustc -vV >/dev/null 2>&1; then
			ci_cache_ok=yes
		else
			ci_cache_ok=no
		fi
	elif "$RUSTC_WRAPPER" rustc -vV >/dev/null 2>&1; then
		ci_cache_ok=yes
	else
		ci_cache_ok=no
	fi

	if [ "$ci_cache_ok" = yes ]; then
		echo "ci: compiler cache in use"
	else
		echo "ci: compiler cache did not start; building without it"
		mkdir -p target
		: > "$ci_cache_off"
		# An empty value, not an unset one: it also overrides a wrapper
		# named in a cargo configuration file.
		RUSTC_WRAPPER=
		export RUSTC_WRAPPER
	fi
	unset ci_cache_ok
else
	echo "ci: no compiler cache configured"
fi
unset ci_cache_off
