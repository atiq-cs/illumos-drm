#!/bin/sh
#
# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 The illumos-drm authors
#
# Checks that nothing the build, the checks or CI run starts Python
# (docs/contributing.md):
#
#   check-no-python.sh [repository root]
#
# Scanned: every tracked makefile (Makefile*, *.mk, Targetdirs), every
# tracked shell script (*.sh, *.ksh, *.bash, and any executable file with
# a "#!" line), which includes myenv.sh and every script a makefile,
# check.sh or a CI step runs, and the workflow files under
# .forgejo/workflows. A line that is not a comment fails when it names a
# Python interpreter (python, python3, python3.9, a path ending in one)
# or a .py file, or names one of the regeneration scripts that
# usr/src/tools/build/python-generators.txt allows to run Python.
#
# python-generators.txt is the one list of the Python files and of
# those regeneration scripts. A tracked .py file or executable Python
# script not on it fails; so does a listed file that is not tracked and
# a listed script that no longer runs Python. The listed scripts
# themselves are not scanned.
#
# Prints every problem with its file and line and exits 1 if there is
# one. The file list comes from git; outside a git work tree, or below its
# top level, the check fails. POSIX sh and awk in the C locale; nawk is
# used where it exists (on illumos /usr/bin/awk may be the old awk).

set -eu

if [ "$#" -gt 1 ]; then
	echo "usage: check-no-python.sh [repository root]" >&2
	exit 1
fi
if [ "$#" -eq 1 ]; then
	ROOT=$1
else
	ROOT=$(cd "$(dirname "$0")/../../../.." && pwd)
fi
cd "$ROOT"
AWK=awk
if command -v nawk >/dev/null 2>&1; then
	AWK=nawk
fi
LC_ALL=C
export LC_ALL

LIST=usr/src/tools/build/python-generators.txt
TMP=$(mktemp -d "${TMPDIR:-/tmp}/check-no-python.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

if ! prefix=$(git rev-parse --show-prefix 2>"$TMP/git.err"); then
	echo "check-no-python: $ROOT is not a git work tree:" >&2
	cat "$TMP/git.err" >&2
	exit 1
fi
if [ -n "$prefix" ]; then
	echo "check-no-python: $ROOT is not the top of its git work tree" >&2
	exit 1
fi
if ! git ls-files -s > "$TMP/files" 2>"$TMP/git.err"; then
	echo "check-no-python: cannot list the tracked files:" >&2
	cat "$TMP/git.err" >&2
	exit 1
fi
if [ ! -s "$TMP/files" ]; then
	echo "check-no-python: no tracked files in $ROOT" >&2
	exit 1
fi
if [ ! -f "$LIST" ]; then
	echo "check-no-python: $LIST is missing" >&2
	exit 1
fi

LIST=$LIST FILES=$TMP/files "$AWK" '
function problem(s) {
	print "check-no-python: " s
	nprob++
}

function is_comment(s) {
	return s ~ /^[ \t]*#/
}

# The first match of a Python interpreter or a .py file in s, or "".
function python_in(s) {
	if (match(s, PYRE) || match(s, DOTPY))
		return substr(s, RSTART, RLENGTH)
	return ""
}

function basename(p) {
	sub(/.*\//, "", p)
	return p
}

# Scans one file; with only_python set, returns whether a non-comment
# line runs Python and reports nothing.
function scan(f, only_python,    line, n, r, hit, k, found) {
	n = 0
	found = 0
	while ((r = (getline line < f)) > 0) {
		n++
		if (n == 1 && line ~ /^#!/) {
			if (python_in(line) != "") {
				if (only_python)
					found = 1
				else
					problem(f ":1: runs Python: " line)
			}
			continue
		}
		if (is_comment(line))
			continue
		hit = python_in(line)
		if (hit != "") {
			if (only_python)
				found = 1
			else
				problem(f ":" n ": runs Python (" hit "): " line)
		}
		if (only_python)
			continue
		for (k in SCRIPT) {
			if (index(line, k) > 0 || index(line, SHORT[k]) > 0)
				problem(f ":" n ": names " k ", which runs Python: " line)
		}
	}
	if (r < 0)
		problem(f ": cannot read")
	close(f)
	return found
}

function first_line(f,    line) {
	line = ""
	if ((getline line < f) <= 0)
		line = ""
	close(f)
	return line
}

BEGIN {
	PYRE = "(^|[^A-Za-z0-9_.-])pyth" "on[0-9.]*([^A-Za-z0-9_.-]|$)"
	DOTPY = "[.]p" "y([^A-Za-z0-9_]|$)"
	list = ENVIRON["LIST"]
	files = ENVIRON["FILES"]
	nprob = 0

	n = 0
	while ((r = (getline line < list)) > 0) {
		n++
		if (line ~ /^[ \t]*(#|$)/)
			continue
		if (split(line, w, " ") != 2 || (w[1] != "py" && w[1] != "script")) {
			problem(list ":" n ": not \"py <path>\" or \"script <path>\": " line)
			continue
		}
		if (w[1] == "py") {
			PY[w[2]] = n
			npy++
		} else {
			SCRIPT[w[2]] = n
			SHORT[w[2]] = w[2]
			sub(/^usr\/src\//, "", SHORT[w[2]])
			nscr++
		}
	}
	if (r < 0)
		problem(list ": cannot read")
	close(list)

	nf = 0
	while ((getline line < files) > 0) {
		t = index(line, "\t")
		mode = substr(line, 1, 6)
		path = substr(line, t + 1)
		if (mode != "100644" && mode != "100755")
			continue
		TRACKED[path] = 1
		F[++nf] = path
		M[nf] = mode
	}
	close(files)

	nmk = nsh = nwf = 0
	for (i = 1; i <= nf; i++) {
		f = F[i]
		b = basename(f)
		shebang = ""
		if (M[i] == "100755") {
			shebang = first_line(f)
			if (shebang !~ /^#!/)
				shebang = ""
		}
		if (b ~ /[.]py$/ || (shebang != "" && python_in(shebang) != "" && b !~ /[.](sh|ksh|bash)$/)) {
			if (!(f in PY))
				problem(f ": Python file not listed in " list)
			continue
		}
		if (f in SCRIPT)
			continue
		if (b ~ /^Makefile/ || b ~ /[.]mk$/ || b == "Targetdirs") {
			nmk++
			scan(f, 0)
		} else if (f ~ /^[.]forgejo\/workflows\/[^\/]*[.]ya?ml$/) {
			nwf++
			scan(f, 0)
		} else if (b ~ /[.](sh|ksh|bash)$/ || shebang != "") {
			nsh++
			scan(f, 0)
		}
	}
	for (p in PY)
		if (!(p in TRACKED))
			problem(list ":" PY[p] ": " p " is listed but not tracked")
	for (p in SCRIPT) {
		if (!(p in TRACKED))
			problem(list ":" SCRIPT[p] ": " p " is listed but not tracked")
		else if (!scan(p, 1))
			problem(list ":" SCRIPT[p] ": " p " runs no Python; remove it from the list")
	}
	if (nwf == 0)
		problem("no workflow file under .forgejo/workflows")
	if (nprob > 0) {
		print "check-no-python: " nprob " problem(s)"
		exit 1
	}
	printf "check-no-python: no Python in the build, check or CI path " \
	    "(%d makefiles, %d shell scripts, %d workflow files scanned; " \
	    "%d Python generators and %d regeneration scripts listed)\n",
	    nmk, nsh, nwf, npy, nscr
}
' </dev/null
