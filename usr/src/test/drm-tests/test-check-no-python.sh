#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
#
# Host regression tests for the no-Python guard (check-no-python.sh).
#
# Copies the guard, its list, the listed files, two makefiles, check.sh,
# myenv.sh and the workflow into a scratch git work tree, then asserts
# that the unchanged copy passes and that each edit below fails with the
# right file and line named. Everything lives in one mktemp -d directory,
# removed at exit. The interpreter name and the file suffix are built
# from pieces, so this file does not trip the guard itself.

set -eu
LC_ALL=C
export LC_ALL

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/../../../.." && pwd -P)
guard=usr/src/tools/build/check-no-python.sh
list=usr/src/tools/build/python-generators.txt
[ -r "$repo/$guard" ] || { echo "FAIL: cannot read $repo/$guard" >&2; exit 1; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/check-no-python-test-XXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

fail() {
	echo "FAIL: $*" >&2
	exit 1
}

py=pyth
py=${py}on3
dotpy=.p
dotpy=${dotpy}y
mk=usr/src/Makefile
mk2=usr/src/uts/intel/drm_core/Makefile
chk=usr/src/tools/build/check.sh
wf=.forgejo/workflows/ci.yml
regen=$(awk '$1 == "script" { print $2; exit }' "$repo/$list")
[ -n "$regen" ] || fail "no regeneration script in $list"

base=$tmp/base
mkdir "$base"
files="$guard $list $mk $mk2 $chk $wf myenv.sh $(awk '$1 == "py" || $1 == "script" { print $2 }' "$repo/$list")"
# shellcheck disable=SC2086
(cd "$repo" && tar cf - $files) | (cd "$base" && tar xf -)

n=0
# new_case: a fresh copy of the base in $c; the edits follow, then run.
new_case() {
	n=$((n + 1))
	c=$tmp/case$n
	cp -R "$base" "$c"
}

# run: commits the copy to a fresh index and runs the guard on it.
run() {
	(cd "$c" && git init -q . && git add -A .) || fail "git init in $c"
	set +e
	sh "$c/$guard" "$c" > "$c.out" 2>&1
	rc=$?
	set -e
}

lines() {
	wc -l < "$c/$1" | tr -d ' '
}

# expect_fail <name> <text the output must contain>
expect_fail() {
	run
	[ "$rc" -eq 1 ] || { cat "$c.out" >&2; fail "$1: exit $rc, expected 1"; }
	grep -F -- "$2" "$c.out" >/dev/null || { cat "$c.out" >&2; fail "$1: no \"$2\" in the output"; }
	echo "PASS $1"
}

expect_pass() {
	run
	[ "$rc" -eq 0 ] || { cat "$c.out" >&2; fail "$1: exit $rc, expected 0"; }
	grep '^check-no-python: no Python in the build' "$c.out" >/dev/null || { cat "$c.out" >&2; fail "$1: no success line"; }
	echo "PASS $1"
}

new_case
expect_pass "unchanged copy"

new_case
printf '\t%s x%s\n' "$py" "$dotpy" >> "$c/$mk"
expect_fail "makefile recipe" "check-no-python: $mk:$(lines "$mk"): runs Python"

new_case
printf 'gen:\n\t$(PY) tool%s\n' "$dotpy" >> "$c/$mk2"
expect_fail "makefile naming a Python source" "check-no-python: $mk2:$(lines "$mk2"): runs Python"

new_case
printf '%s x%s\n' "$py" "$dotpy" >> "$c/$chk"
expect_fail "check script" "check-no-python: $chk:$(lines "$chk"): runs Python"

new_case
printf '/usr/bin/%s -c 1\n' "$py" >> "$c/myenv.sh"
expect_fail "interpreter by path in myenv.sh" "check-no-python: myenv.sh:$(lines myenv.sh): runs Python"

new_case
printf '      - run: %s x%s\n' "$py" "$dotpy" >> "$c/$wf"
expect_fail "workflow step" "check-no-python: $wf:$(lines "$wf"): runs Python"

new_case
mkdir -p "$c/usr/src/tools/new"
printf '#!/bin/sh\n%s -m json.tool < /dev/null\n' "$py" > "$c/usr/src/tools/new/step.sh"
expect_fail "new shell script" "check-no-python: usr/src/tools/new/step.sh:2: runs Python"

new_case
printf 'sh %s\n' "$regen" >> "$c/$chk"
expect_fail "check script running the regeneration script" "check-no-python: $chk:$(lines "$chk"): names $regen"

new_case
printf 'print(1)\n' > "$c/usr/src/tools/build/new$dotpy"
expect_fail "new Python source" "check-no-python: usr/src/tools/build/new$dotpy: Python file not listed"

new_case
printf '#!/usr/bin/env %s\nprint(1)\n' "$py" > "$c/usr/src/tools/build/newtool"
chmod 755 "$c/usr/src/tools/build/newtool"
expect_fail "new executable Python script" "check-no-python: usr/src/tools/build/newtool: Python file not listed"

new_case
printf 'py usr/src/tools/missing%s\n' "$dotpy" >> "$c/$list"
expect_fail "listed file not tracked" "usr/src/tools/missing$dotpy is listed but not tracked"

new_case
grep -v "$py" "$repo/$regen" > "$c/$regen"
expect_fail "regeneration script without Python" "$regen runs no Python"

new_case
printf '# %s x%s is only a comment\n\t# %s too\n' "$py" "$dotpy" "$py" >> "$c/$chk"
printf 'sh usr/src/tools/build/check-no-python.sh\n' >> "$c/$chk"
expect_pass "comments and the guard's own name"

c=$base
set +e
sh "$base/$guard" "$base" > "$tmp/nogit.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 1 ] || { cat "$tmp/nogit.out" >&2; fail "outside a git work tree: exit $rc, expected 1"; }
echo "PASS outside a git work tree"

echo "test-check-no-python: all $((n + 1)) cases passed"
