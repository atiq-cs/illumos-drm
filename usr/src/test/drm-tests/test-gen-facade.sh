#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
#
# Host regression tests for the facade generator (gen_facade.sh).
#
# Copies what the generator reads and writes into a scratch tree and
# asserts: the unchanged copy reproduces the committed mapfiles and
# layout program; attributes spread over several lines are recognised;
# an unreadable header and a byte outside ASCII in a parsed declaration
# stop it with exit 1 before any output is written. Everything lives in
# one mktemp -d directory, removed at exit.

set -eu
LC_ALL=C
export LC_ALL

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/../../../.." && pwd -P)
gen=usr/src/tools/facade/gen_facade.sh
[ -r "$repo/$gen" ] || { echo "FAIL: cannot read $repo/$gen" >&2; exit 1; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/gen-facade-test-XXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

fail() {
	echo "FAIL: $*" >&2
	exit 1
}

bind=usr/src/uts/common/io/drm/drm-facade-sys/src/bindings.rs
core=usr/src/uts/common/io/drm/drm_core/drm_core.mapfile
facade=usr/src/uts/common/drm/drm_facade.mapfile
layout=usr/src/tools/facade/facade_layout.c
table=usr/src/tools/xtask/src/facade_table.rs
(cd "$repo" && tar cf "$tmp/base.tar" usr/src/uts/common/drm usr/src/tools/facade \
    usr/src/uts/common/io/drm/drm-facade-sys/src "$core" "$table") ||
    fail "cannot copy the generator's files"

n=0
# new_case: a fresh copy in $c with the four outputs emptied.
new_case() {
	n=$((n + 1))
	c=$tmp/case$n
	mkdir "$c"
	(cd "$c" && tar xf "$tmp/base.tar") || fail "cannot unpack the copy"
	for f in "$core" "$facade" "$layout" "$table"; do
		: > "$c/$f"
	done
}

run() {
	set +e
	sh "$repo/$gen" "$c" > "$c.out" 2>&1
	rc=$?
	set -e
}

# expect_stop <name> <text the output must contain>
expect_stop() {
	run
	[ "$rc" -eq 1 ] || { cat "$c.out" >&2; fail "$1: exit $rc, expected 1"; }
	grep -F -- "$2" "$c.out" >/dev/null || { cat "$c.out" >&2; fail "$1: no \"$2\" in the output"; }
	for f in "$core" "$facade" "$layout" "$table"; do
		[ ! -s "$c/$f" ] || fail "$1: $f was written"
	done
	echo "PASS $1"
}

new_case
run
[ "$rc" -eq 0 ] || { cat "$c.out" >&2; fail "unchanged copy: exit $rc"; }
grep '^facade: [0-9]* functions, [0-9]* variables, [0-9]* structures, [0-9]* offsets$' "$c.out" >/dev/null ||
    { cat "$c.out" >&2; fail "unchanged copy: no summary line"; }
for f in "$core" "$facade" "$layout"; do
	cmp -s "$repo/$f" "$c/$f" || fail "unchanged copy: $f differs from the committed one"
done
echo "PASS unchanged copy"

new_case
cat >> "$c/$bind" <<'EOF'
#[repr(C,
    packed)]
#[derive(
    Debug, Copy, Clone
)]
pub struct zz_multiline {
    pub x: u32,
}
EOF
run
[ "$rc" -eq 0 ] || { cat "$c.out" >&2; fail "multiline attributes: exit $rc"; }
grep -F 'OFF("zz_multiline", zz_multiline, x);' "$c/$layout" >/dev/null ||
    fail "multiline attributes: zz_multiline missing from $layout"
grep -F 'offset_of!(f::zz_multiline, x)' "$c/$table" >/dev/null ||
    fail "multiline attributes: zz_multiline missing from $table"
echo "PASS multiline attributes"

new_case
ln -s missing-target.h "$c/usr/src/uts/common/drm/aa-unreadable.h"
expect_stop "unreadable header" "gen_facade: cannot read $c/usr/src/uts/common/drm/aa-unreadable.h"

new_case
printf 'unsafe extern "C" {\n    pub fn caf\303\251();\n}\n' >> "$c/$bind"
expect_stop "byte outside ASCII in an extern block" "byte outside ASCII in an extern block"

new_case
printf '#[repr(C)]\npub struct zz_ascii {\n    pub caf\303\251: u32,\n}\n' >> "$c/$bind"
expect_stop "byte outside ASCII in a structure body" "byte outside ASCII in a structure body"

new_case
printf '#[repr(C)]\npub struct caf\303\251 {\n    pub a: u32,\n}\n' >> "$c/$bind"
expect_stop "byte outside ASCII in a structure name" "byte outside ASCII in a structure header"

new_case
printf '/* \303\251struct zz_hdr { int a; }; */\n' > "$c/usr/src/uts/common/drm/zz-ascii.h"
expect_stop "byte outside ASCII before struct in a header" "byte outside ASCII before \"struct zz_hdr\" in a header"

echo "test-gen-facade: all $n cases passed"
