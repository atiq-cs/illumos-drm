#!/bin/sh
#
# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 The illumos-drm authors
#
# Checks that the build, the checks and CI do not start Python
# (docs/contributing.md):
#
#   check-no-python.sh [repository root]
#
# Scanned, among the tracked files (symbolic links are classified by
# their own name and read through; links to directories are not
# followed):
#
#   makefiles and make fragments: Makefile*, makefile*, GNUmakefile*,
#     Targetdirs, *.mk, *.mak, *.inc, *.am;
#   shell scripts: *.sh, *.ksh, *.bash, and any file whose first line
#     starts with "#!", whatever its mode;
#   everything under .forgejo/;
#   every file without a suffix, except the documentation names listed
#     in DOCS below.
#
# A line that is not a comment fails when it names a Python interpreter
# (python, python3, python3.9, a path ending in one) or a .py file, or
# names one of the regeneration scripts that python-generators.txt allows
# to run Python, by its path or any trailing part of it (generate.sh,
# ./generate.sh, uapi/generate.sh, $ROOT/usr/src/tools/uapi/generate.sh),
# but not a same-named script in another directory.
#
# Not seen: a helper that is run or sourced under a name in none of
# these classes (helper.txt, say), and an interpreter whose name is
# assembled at run time or passed in from the environment ($PYTHON).
# The check is meant to catch accidents and plain additions, not a
# deliberate evasion.
#
# usr/src/tools/build/python-generators.txt is the one list of the
# Python files and of those regeneration scripts. A tracked .py file or
# Python "#!" script not on it fails; so does a listed file that is not
# tracked and a listed script that no longer runs Python. The listed
# scripts themselves are not scanned.
#
# Prints every problem with its file and line and exits 1 if there is
# one. The file list comes from git; outside a git work tree, below its
# top level, when git fails, or for a name that git still quotes (a
# control character, '"' or '\'), the check fails. POSIX sh and awk in
# the C locale; nawk is used where it exists (on illumos /usr/bin/awk
# may be the old awk).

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
if ! git -c core.quotePath=false ls-files -s > "$TMP/files" 2>"$TMP/git.err"; then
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

# The tracked symbolic links that point to a directory (awk cannot tell,
# and some awks stop on reading a directory).
"$AWK" '/^120000 / { sub(/^[^\t]*\t/, ""); print }' "$TMP/files" > "$TMP/links"
: > "$TMP/linkdirs"
while IFS= read -r p; do
	if [ -d "$p" ]; then
		printf '%s\n' "$p" >> "$TMP/linkdirs"
	fi
done < "$TMP/links"

LIST=$LIST FILES=$TMP/files LINKDIRS=$TMP/linkdirs "$AWK" '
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

# Whether the path token t names the regeneration script k: after a
# leading component that stands for a directory ($ROOT, ${ROOT}, $(ROOT),
# the end of "$(dirname "$0")" or "${0%/*}") and leading "." and ".."
# components, the components of t are the last ones of k; a component
# with a variable in it matches any one.
function names(t, k,    nt, tc, nk, kc, i, j, first) {
	nt = split(t, tc, "/")
	nk = split(k, kc, "/")
	first = 1
	while (first <= nt && (tc[first] == "" || tc[first] == "." || tc[first] == ".." ||
	    (first == 1 && tc[first] ~ /[$(){}]/)))
		first++
	if (first > nt || nt - first + 1 > nk)
		return 0
	j = nk
	for (i = nt; i >= first; i--) {
		if (tc[i] == "" || tc[i] == ".")
			continue
		if (j < 1)
			return 0
		if (index(tc[i], "$") == 0 && tc[i] != kc[j])
			return 0
		j--
	}
	return 1
}

# The regeneration script that line s names, or "".
function script_in(s,    k, b, t, p, off, e, j) {
	for (k in SCRIPT) {
		b = basename(k)
		t = s
		off = 0
		while ((p = index(t, b)) > 0) {
			e = off + p + length(b)
			if (substr(s, e, 1) !~ /[A-Za-z0-9_.-]/) {
				j = off + p - 1
				while (j >= 1 && substr(s, j, 1) ~ /[A-Za-z0-9_.\/${}()-]/)
					j--
				if (names(substr(s, j + 1, e - j - 1), k))
					return k
			}
			t = substr(t, p + 1)
			off += p
		}
	}
	return ""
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
		k = script_in(line)
		if (k != "")
			problem(f ":" n ": names " k ", which runs Python: " line)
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
	# Files without a suffix that are documentation, not scanned.
	DOCS = "^(README.*|LICENSE.*|COPYING.*|SOURCES|PIN)$"
	list = ENVIRON["LIST"]
	files = ENVIRON["FILES"]
	linkdirs = ENVIRON["LINKDIRS"]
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
			nscr++
		}
	}
	if (r < 0)
		problem(list ": cannot read")
	close(list)

	while ((getline line < linkdirs) > 0)
		LINKDIR[line] = 1
	close(linkdirs)

	nf = 0
	while ((getline line < files) > 0) {
		t = index(line, "\t")
		mode = substr(line, 1, 6)
		path = substr(line, t + 1)
		if (mode != "100644" && mode != "100755" && mode != "120000")
			continue
		if (substr(path, 1, 1) == "\"") {
			problem(path ": git quotes this name (a control character, a quote or a backslash); it cannot be checked")
			continue
		}
		if (path in LINKDIR)
			continue
		TRACKED[path] = 1
		F[++nf] = path
	}
	close(files)

	nmk = nsh = nci = nother = 0
	for (i = 1; i <= nf; i++) {
		f = F[i]
		b = basename(f)
		shebang = first_line(f)
		if (shebang !~ /^#!/)
			shebang = ""
		if (b ~ /[.]py$/ || (shebang != "" && python_in(shebang) != "" && b !~ /[.](sh|ksh|bash)$/)) {
			if (!(f in PY))
				problem(f ": Python file not listed in " list)
			continue
		}
		if (f in SCRIPT)
			continue
		if (b ~ /^(Makefile|makefile|GNUmakefile)/ || b == "Targetdirs" || b ~ /[.](mk|mak|inc|am)$/) {
			nmk++
			scan(f, 0)
		} else if (f ~ /^[.]forgejo\//) {
			nci++
			scan(f, 0)
		} else if (b ~ /[.](sh|ksh|bash)$/ || shebang != "") {
			nsh++
			scan(f, 0)
		} else if (b !~ /.[.]/ && b !~ DOCS) {
			nother++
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
	if (nci == 0)
		problem("no file under .forgejo")
	if (nprob > 0) {
		print "check-no-python: " nprob " problem(s)"
		exit 1
	}
	printf "check-no-python: no Python in the build, check or CI path " \
	    "(%d makefiles and fragments, %d shell scripts, %d CI files, " \
	    "%d other files without a suffix scanned; " \
	    "%d Python generators and %d regeneration scripts listed)\n",
	    nmk, nsh, nci, nother, npy, nscr
}
' </dev/null
