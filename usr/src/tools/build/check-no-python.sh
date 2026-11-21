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
# The match is lexical. A line that is not a comment fails when it names
# a Python interpreter (python, python3, python3.9, a path ending in one)
# or a .py file, also in plain text such as a message, or when it
# contains the basename of a regeneration script that
# python-generators.txt allows to run Python as a whole file name: not
# next to a letter, digit, "_", ".", "-" or "+" (generate.sh,
# ./generate.sh, "$(dirname "$0")/generate.sh" and any other directory
# before it all count; regenerate.sh and generate.sh.in do not). The
# make command prefixes "+", "-" and "@" at the start of a word are not
# part of a name: a recipe line "+generate.sh" counts. Every listed
# basename is looked for on every line. A "names <file> <basename>" line
# of the list allows one scanned file to contain that basename, for a
# different script of the same name.
#
# Not seen: a helper that is run or sourced under a name in none of
# these classes (helper.txt, say), and an interpreter whose name is
# assembled at run time or passed in from the environment ($PYTHON).
# Nor does it tell which script a file with a "names" line means: the
# line allows the basename everywhere in that file, so such a file could
# run the listed regeneration script unnoticed. A new "names" line is to
# be reviewed like a new generator.
# The check is meant to catch accidents and plain additions, not a
# deliberate evasion.
#
# usr/src/tools/build/python-generators.txt is the one list of the
# Python files and of those regeneration scripts. A tracked .py file or
# Python "#!" script not on it fails; so does a listed file that is not
# tracked, a listed script that no longer runs Python, and a "names"
# line whose file is not tracked or no longer contains the basename.
# The listed scripts themselves are not scanned.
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

# The first match of a Python interpreter or a .py file in s, or "". An
# interpreter name does not count next to a letter, digit, "_", "." or
# "-", except after a run of the make command prefixes "+", "-" and
# "@" that starts a word: a recipe line "-python3 x" counts.
function python_in(s) {
	if (match(s, PYRE) || match(s, PYPRE) || match(s, DOTPY))
		return substr(s, RSTART, RLENGTH)
	return ""
}

function basename(p) {
	sub(/.*\//, "", p)
	return p
}

# Whether line s contains b as a whole file name: not next to a letter,
# digit, "_", ".", "-" or "+". A run of the make command prefixes
# "+", "-" and "@" that starts a word is not part of a name:
# "<tab>+generate.sh" counts, "pre+generate.sh" does not. No path is
# looked at: any directory before the name counts.
function has_name(s, b,    t, p, off, q, e, j) {
	t = s
	off = 0
	while ((p = index(t, b)) > 0) {
		q = off + p
		e = q + length(b)
		if (substr(s, e, 1) !~ /[A-Za-z0-9_.+-]/) {
			if (q == 1 || substr(s, q - 1, 1) !~ /[A-Za-z0-9_.+-]/)
				return 1
			j = q - 1
			while (j >= 1 && substr(s, j, 1) ~ /[@+-]/)
				j--
			if (j < q - 1 && (j == 0 || substr(s, j, 1) ~ /[ \t]/))
				return 1
		}
		t = substr(t, p + 1)
		off += p
	}
	return 0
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
					problem(f ":1: names Python: " line)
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
				problem(f ":" n ": names Python (" hit "): " line)
		}
		if (only_python)
			continue
		for (k in SCRIPTBASE) {
			if (!has_name(line, k))
				continue
			if ((f SUBSEP k) in NAMES)
				NAMESEEN[f, k] = 1
			else
				problem(f ":" n ": names the regeneration script " k ": " line)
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
	PYPRE = "(^|[ \t])[@+-]+pyth" "on[0-9.]*([^A-Za-z0-9_.-]|$)"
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
		nw = split(line, w, " ")
		if (!((nw == 2 && (w[1] == "py" || w[1] == "script")) || (nw == 3 && w[1] == "names"))) {
			problem(list ":" n ": not \"py <path>\", \"script <path>\" or \"names <file> <basename>\": " line)
			continue
		}
		if (w[1] == "py") {
			PY[w[2]] = n
			npy++
		} else if (w[1] == "script") {
			SCRIPT[w[2]] = n
			SCRIPTBASE[basename(w[2])] = 1
			nscr++
		} else {
			NAMES[w[2], w[3]] = n
			NAMESFILE[w[2], w[3]] = w[2]
			NAMESBASE[w[2], w[3]] = w[3]
			nnames++
		}
	}
	if (r < 0)
		problem(list ": cannot read")
	close(list)
	for (e in NAMES)
		if (!(NAMESBASE[e] in SCRIPTBASE))
			problem(list ":" NAMES[e] ": " NAMESBASE[e] " is not the name of a listed script")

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
	for (e in NAMES) {
		if (!(NAMESFILE[e] in TRACKED))
			problem(list ":" NAMES[e] ": " NAMESFILE[e] " is listed but not tracked")
		else if (!(e in NAMESEEN))
			problem(list ":" NAMES[e] ": " NAMESFILE[e] " no longer names " NAMESBASE[e] "; remove the line")
	}
	if (nci == 0)
		problem("no file under .forgejo")
	if (nprob > 0) {
		print "check-no-python: " nprob " problem(s)"
		exit 1
	}
	printf "check-no-python: no line names Python in the build, check or CI files " \
	    "(%d makefiles and fragments, %d shell scripts, %d CI files, " \
	    "%d other files without a suffix scanned; %d Python generators, " \
	    "%d regeneration scripts and %d names entries listed)\n",
	    nmk, nsh, nci, nother, npy, nscr, nnames
}
' </dev/null
