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
regen_dir=${regen%/*}
regen_base=${regen##*/}
regen_last=${regen_dir##*/}
names_msg="names the regeneration script $regen_base"

base=$tmp/base
mkdir "$base"
files="$guard $list $mk $mk2 $chk $wf myenv.sh $(awk '($1 == "py" || $1 == "script" || $1 == "names") && !seen[$2]++ { print $2 }' "$repo/$list")"
# shellcheck disable=SC2086
(cd "$repo" && tar cf "$tmp/base.tar" $files) || fail "cannot copy the files"
(cd "$base" && tar xf "$tmp/base.tar") || fail "cannot unpack the copy"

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
	grep '^check-no-python: no line names Python in the build' "$c.out" >/dev/null || { cat "$c.out" >&2; fail "$1: no success line"; }
	echo "PASS $1"
}

new_case
expect_pass "unchanged copy"

new_case
printf '\t%s x%s\n' "$py" "$dotpy" >> "$c/$mk"
expect_fail "makefile recipe" "check-no-python: $mk:$(lines "$mk"): names Python"

new_case
printf 'gen:\n\t$(PY) tool%s\n' "$dotpy" >> "$c/$mk2"
expect_fail "makefile naming a Python source" "check-no-python: $mk2:$(lines "$mk2"): names Python"

new_case
printf '%s x%s\n' "$py" "$dotpy" >> "$c/$chk"
expect_fail "check script" "check-no-python: $chk:$(lines "$chk"): names Python"

new_case
printf '/usr/bin/%s -c 1\n' "$py" >> "$c/myenv.sh"
expect_fail "interpreter by path in myenv.sh" "check-no-python: myenv.sh:$(lines myenv.sh): names Python"

new_case
printf '      - run: %s x%s\n' "$py" "$dotpy" >> "$c/$wf"
expect_fail "workflow step" "check-no-python: $wf:$(lines "$wf"): names Python"

new_case
mkdir -p "$c/usr/src/tools/new"
printf '#!/bin/sh\n%s -m json.tool < /dev/null\n' "$py" > "$c/usr/src/tools/new/step.sh"
expect_fail "new shell script" "check-no-python: usr/src/tools/new/step.sh:2: names Python"

new_case
printf 'sh %s\n' "$regen" >> "$c/$chk"
expect_fail "check script running the regeneration script" "check-no-python: $chk:$(lines "$chk"): $names_msg"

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

# A file is a script by its "#!" line, whatever its mode and suffix.
new_case
printf '#!/bin/sh\n%s -c 1\n' "$py" > "$c/usr/src/tools/build/helper.cfg"
expect_fail "non-executable #! script with a suffix" "check-no-python: usr/src/tools/build/helper.cfg:2: names Python"

# Makefile names and included fragments.
for m in makefile GNUmakefile rules.mak rules.inc rules.am; do
	new_case
	mkdir -p "$c/usr/src/tools/new"
	printf 'all:\n\t%s x%s\n' "$py" "$dotpy" > "$c/usr/src/tools/new/$m"
	expect_fail "make file $m" "check-no-python: usr/src/tools/new/$m:2: names Python"
done

# Everything under .forgejo, not only the workflows.
new_case
mkdir -p "$c/.forgejo/actions"
printf 'run: %s -c 1\n' "$py" > "$c/.forgejo/actions/setup.txt"
expect_fail "file under .forgejo" "check-no-python: .forgejo/actions/setup.txt:1: names Python"

# A symbolic link is classified by its own name and read through.
new_case
printf '%s -c 1\n' "$py" > "$c/usr/src/tools/build/payload.dat"
ln -s payload.dat "$c/usr/src/tools/build/link.sh"
expect_fail "symbolic link to a script" "check-no-python: usr/src/tools/build/link.sh:1: names Python"

new_case
printf 'print(1)\n' > "$c/usr/src/tools/build/payload.dat"
ln -s payload.dat "$c/usr/src/tools/build/link$dotpy"
expect_fail "symbolic link named as Python" "check-no-python: usr/src/tools/build/link$dotpy: Python file not listed"

# A file without a suffix and without "#!" is scanned; a documentation
# name is not.
new_case
printf '%s -c 1\n' "$py" > "$c/usr/src/tools/build/helper"
expect_fail "file without a suffix" "check-no-python: usr/src/tools/build/helper:1: names Python"

new_case
printf 'Run %s x%s by hand.\n' "$py" "$dotpy" > "$c/usr/src/tools/build/README"
expect_pass "documentation name"

# The basename of the regeneration script as a whole file name, whatever
# comes before it (no path is looked at).
for call in "sh $regen_base" "sh ./$regen_base" "sh x/./$regen_base" \
    "sh \"\$(dirname \"\$0\")/$regen_base\"" "sh \"a\"/$regen_base" \
    "cd $regen_dir && sh $regen_base" "sh \"\${0%/*}/$regen_base\"" "x=\`echo $regen_base\`" \
    "sh $regen_dir/./$regen_base" "sh $regen_dir/../$regen_last/$regen_base" \
    "sh \"usr/src/tools/other\"/$regen_base"; do
	new_case
	printf '%s\n' "$call" >> "$c/$chk"
	expect_fail "basename as: $call" "check-no-python: $chk:$(lines "$chk"): $names_msg"
done

# One case for each character class on each side of the name.
for call in "sh pre+$regen_base" "sh re$regen_base" "cat $regen_base.in" \
    "sh X$regen_base" "sh 1$regen_base" "sh _$regen_base" "sh .$regen_base" \
    "sh my-$regen_base" "cat ${regen_base}X" "cat ${regen_base}x" \
    "cat ${regen_base}1" "cat ${regen_base}_" "cat ${regen_base}+x" \
    "cat ${regen_base}-old"; do
	new_case
	printf '%s\n' "$call" >> "$c/$chk"
	expect_pass "not the basename: $call"
done

# A make command prefix before the name is not part of it.
for prefix in + - @ -@ @+; do
	new_case
	printf 'regen:\n\t%s%s\n' "$prefix" "$regen_base" >> "$c/$mk"
	expect_fail "make recipe with prefix $prefix" "check-no-python: $mk:$(lines "$mk"): $names_msg"
done

# The same for an interpreter: "-" before it is a make prefix at the
# start of a word, and part of another name elsewhere.
for prefix in + - @ -@ @-; do
	new_case
	printf 'regen:\n\t%s%s -c 1\n' "$prefix" "$py" >> "$c/$mk"
	expect_fail "make recipe running Python with prefix $prefix" "check-no-python: $mk:$(lines "$mk"): names Python"
done

new_case
printf 'echo my-%s-tool x-%s\n' "$py" "$py" >> "$c/$chk"
expect_pass "interpreter name inside another name"

# Two listed scripts: a names line for one does not hide the other on the
# same line, and both may be allowed together.
new_case
printf '%s -c 1\n' "$py" > "$c/second.sh"
printf 'script second.sh\nnames %s second.sh\n' "$chk" >> "$c/$list"
printf 'echo second.sh; sh %s\n' "$regen" >> "$c/$chk"
expect_fail "allowed basename beside a forbidden one" "check-no-python: $chk:$(lines "$chk"): $names_msg"

new_case
printf '%s -c 1\n' "$py" > "$c/second.sh"
printf 'script second.sh\nnames %s second.sh\nnames %s %s\n' "$chk" "$chk" "$regen_base" >> "$c/$list"
printf 'sh %s; sh second.sh\n' "$regen_base" >> "$c/$chk"
expect_pass "two allowed basenames on one line"

# A "names" line allows one file to contain the basename.
new_case
printf 'sh "usr/src/tools/other"/%s\n' "$regen_base" >> "$c/$chk"
printf 'names %s %s\n' "$chk" "$regen_base" >> "$c/$list"
expect_pass "basename in a file with a names line"

new_case
printf 'names usr/src/tools/missing.sh %s\n' "$regen_base" >> "$c/$list"
expect_fail "names line for a file that is not tracked" "usr/src/tools/missing.sh is listed but not tracked"

new_case
printf 'names %s %s\n' "$chk" "$regen_base" >> "$c/$list"
expect_fail "names line for a file without the basename" "$chk no longer names $regen_base"

new_case
printf 'names %s other.sh\n' "$chk" >> "$c/$list"
expect_fail "names line for a basename of no listed script" "other.sh is not the name of a listed script"

# The wiring: the real check.sh runs the guard and its test under the
# .git condition. No other test exercises it, so this checks its text.
awk -v g="sh $guard" -v t="sh usr/src/test/drm-tests/test-check-no-python.sh" '
	$0 == "if [ -e .git ] || [ -L .git ]; then" { inif = 1; next }
	inif && $0 == "else" { done = 1; inif = 0 }
	inif { sub(/^[ \t]+/, ""); if ($0 == g) sg = 1; if ($0 == t) st = 1 }
	END { exit !(done && sg && st) }
' "$repo/$chk" || fail "check.sh does not run the guard and its test under the .git condition"
echo "PASS check.sh wiring"

# Names git would quote: non-ASCII ones are read as they are; a name it
# still quotes fails.
new_case
printf '%s -c 1\n' "$py" > "$c/usr/src/tools/build/helper$(printf '\303\251').sh"
expect_fail "non-ASCII shell script name" "check-no-python: usr/src/tools/build/helper$(printf '\303\251').sh:1: names Python"

new_case
printf 'print(1)\n' > "$c/usr/src/tools/build/payload$(printf '\303\251')$dotpy"
expect_fail "non-ASCII Python file name" "check-no-python: usr/src/tools/build/payload$(printf '\303\251')$dotpy: Python file not listed"

new_case
printf 'echo 1\n' > "$c/usr/src/tools/build/q\"uote.sh"
expect_fail "name that git quotes" "git quotes this name"

c=$base
set +e
sh "$base/$guard" "$base" > "$tmp/nogit.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 1 ] || { cat "$tmp/nogit.out" >&2; fail "outside a git work tree: exit $rc, expected 1"; }
echo "PASS outside a git work tree"

echo "test-check-no-python: all $((n + 2)) cases passed"
