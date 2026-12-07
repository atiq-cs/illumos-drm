#!/bin/sh
#
# SPDX-License-Identifier: MIT
# Copyright 2026 The illumos-drm authors
#
# Checks that Linux files built into i915n are MIT-compatible: every SPDX
# expression is MIT or offers MIT as an alternative ("GPL-2.0 OR MIT"),
# or, without SPDX, the file has the MIT permission notice or the HPND
# one ("Permission to use, copy, modify, distribute, and sell"). Prints
# every refused file and exits 1 if any.
#
#   check-licences.sh <linux tree> <file of tree-relative paths>
#
# The list may be /dev/fd/0. Blank lines are skipped. Each file is read
# as UTF-8 text: the head is its first 6000 characters (CR LF and CR
# count as one line break, an invalid byte sequence as one character);
# SPDX tags are looked for on the first 60 lines of the head, which are
# split at every Unicode line break; without a tag the head must contain
# one of the two notices.
#
# Every tag on those lines must pass, a tag with nothing after its colon
# included (its expression is empty), and the refusal names the first
# one that does not. An expression passes if it parses, has no AND and
# no WITH, and one of its identifiers is exactly MIT. It parses if it is
# one or more identifiers (runs of letters, digits, ".", "+" and "-")
# joined by OR, with balanced parentheses around sub-expressions, nested
# at most 32 deep: a deeper parenthesis makes the expression unparsable
# (no real licence expression comes near it; the limit keeps the parser
# from exhausting the stack of an awk on a long run of parentheses). An
# operator is a word in all upper or all lower case: OR or or, AND or
# and, WITH or with. The same word in mixed case (Or, oR, And) is
# neither an operator nor an identifier, so the expression does not
# parse. The older rule only looked at the first tag, did not see a
# lowercase AND and did not need an operator between identifiers; it
# accepted "GPL-2.0 and MIT", "GPL-2.0 MIT" and an MIT tag followed by a
# GPL tag on a later line.
#
# A recorded exception is a file the project decided to carry although
# it states no licence, pinned below to the SHA-256 of the exact bytes
# that were reviewed and recorded with its reason in
# usr/src/contrib/linux/README. Those bytes pass without the checks
# above; any other bytes at that path are refused, with their SHA-256,
# until they are reviewed again.
#
# POSIX awk in the C locale, byte by byte. nawk is used where it exists,
# since on illumos /usr/bin/awk may be the old awk (oawk), which has no
# functions or ENVIRON.

# Recorded exceptions: a tree-relative path and the SHA-256 of the
# reviewed bytes per line.
EXCEPTIONS='drivers/gpu/drm/amd/display/modules/inc/mod_power.h 4f5f293c1730c3f98d5bc4923c464c5559de9b5b5df0d49c4b0e2a256cce3f03'

if [ "$#" -lt 2 ]; then
	echo "usage: check-licences.sh <linux tree> <file of tree-relative paths>" >&2
	exit 1
fi
AWK=awk
if command -v nawk >/dev/null 2>&1; then
	AWK=nawk
fi
LC_ALL=C
export LC_ALL
prog='
function ws_alt() {
	# Every Unicode white-space character (the \s of the SPDX pattern).
	return "\t|\n|\013|\014|\r| |\034|\035|\036|\037|\302\205|\302\240|" \
	    "\341\232\200|\342\200[\200-\212]|\342\200\250|\342\200\251|" \
	    "\342\200\257|\342\201\237|\343\200\200"
}

function strip(s) {
	if (match(s, LEAD))
		s = substr(s, RLENGTH + 1)
	if (match(s, TRAIL))
		s = substr(s, 1, RSTART - 1)
	return s
}

# The expression captured by SPDX-License-Identifier:\s*(.+?)\s*(\*/)?\s*$
# on line s, or "" with found = 0 if the line has no tag. A tag with
# nothing after its colon gives "" with found = 1: an empty expression,
# which does not parse (the pattern alone would not see such a tag, and
# an accepted tag elsewhere would let the file pass).
function spdx_expr(s,    i, r, t, v) {
	found = 0
	i = index(s, TAG)
	if (i == 0)
		return ""
	r = substr(s, i + length(TAG))
	found = 1
	if (r == "")
		return ""
	t = r
	if (match(t, LEAD))
		t = substr(t, RLENGTH + 1)
	if (t == "") {
		# Only white space: the lazy group takes the last character.
		match(r, LASTWS)
		return substr(r, RSTART)
	}
	if (match(t, TRAIL))
		t = substr(t, 1, RSTART - 1)
	if (length(t) >= 2 && substr(t, length(t) - 1) == "*/") {
		v = substr(t, 1, length(t) - 2)
		if (match(v, TRAIL))
			v = substr(v, 1, RSTART - 1)
		return v == "" ? "*/" : v
	}
	return t
}

# The operator a word stands for: "OR", "AND" or "WITH" for the word in
# all upper or all lower case, "?" for one of them in mixed case (not an
# operator, and no identifier either), "" for any other word.
function operator(w,    l) {
	l = tolower(w)
	if (l != "or" && l != "and" && l != "with")
		return ""
	if (w == l || w == toupper(w))
		return toupper(w)
	return "?"
}

# expr: term, then any number of OR term; term: an identifier or a
# parenthesised expr. An identifier may carry a WITH exception. Reads TOK[POS..NTOK]; sets HASMIT for an identifier
# that is exactly MIT; returns 0 on a parse error. A parenthesis deeper
# than MAXDEPTH is a parse error, so the two functions never recurse
# deeper than that on any input.
function p_expr() {
	if (!p_term())
		return 0
	while (POS <= NTOK && operator(TOK[POS]) == "OR") {
		POS++
		if (!p_term())
			return 0
	}
	return 1
}

function p_term(    w, ok) {
	if (POS > NTOK)
		return 0
	w = TOK[POS]
	if (w == "(") {
		if (DEPTH >= MAXDEPTH)
			return 0
		POS++
		DEPTH++
		ok = p_expr() && POS <= NTOK && TOK[POS] == ")"
		DEPTH--
		if (!ok)
			return 0
		POS++
		return 1
	}
	if (operator(w) != "" || w !~ /^[A-Za-z0-9.+-]+$/)
		return 0
	POS++
	if (POS <= NTOK && operator(TOK[POS]) == "WITH") {
		POS++
		if (POS > NTOK || operator(TOK[POS]) != "" ||
			TOK[POS] !~ /^[A-Za-z0-9.+-]+$/)
			return 0
		POS++
	} else if (w == "MIT") {
		HASMIT = 1
	}
	return 1
}

# Require a complete OR expression with a bare MIT alternative.
function spdx_ok(e) {
	gsub(/\(/, " ( ", e)
	gsub(/\)/, " ) ", e)
	gsub(WSANY, " ", e)
	NTOK = split(e, TOK, " ")
	POS = 1
	DEPTH = 0
	HASMIT = 0
	return p_expr() && POS > NTOK && HASMIT
}

function nonprintable(cp) {
	return (cp >= 128 && cp <= 160) || cp == 173 || cp == 1564 ||
	    cp == 5760 || cp == 6158 || (cp >= 8192 && cp <= 8207) ||
	    (cp >= 8232 && cp <= 8239) || (cp >= 8287 && cp <= 8303) ||
	    cp == 12288 || (cp >= 57344 && cp <= 63743) || cp == 65279 ||
	    (cp >= 65520 && cp <= 65531) || cp == 65534 || cp == 65535 ||
	    (cp >= 917504 && cp <= 917631) || cp >= 983040
}

# The expression quoted for the message: in single quotes, or double
# quotes if it holds a single quote and no double quote; backslash,
# quote and control characters escaped, non-printing characters as
# \xNN, \uNNNN or \UNNNNNNNN (s is valid UTF-8 here).
function pyrepr(s,    q, out, i, n, c, b, len, cp, k) {
	q = "\047"
	if (index(s, "\047") && !index(s, "\""))
		q = "\""
	out = q
	n = length(s)
	for (i = 1; i <= n; i += len) {
		c = substr(s, i, 1)
		b = ORD[c]
		len = 1
		if (NUL && c == "\300") {
			out = out "\\x00"
			continue
		}
		if (b < 128) {
			if (c == "\\" || c == q)
				out = out "\\" c
			else if (c == "\t")
				out = out "\\t"
			else if (b < 32 || b == 127)
				out = out sprintf("\\x%02x", b)
			else
				out = out c
			continue
		}
		len = b >= 240 ? 4 : b >= 224 ? 3 : 2
		cp = b - (len == 4 ? 240 : len == 3 ? 224 : 192)
		for (k = 1; k < len; k++)
			cp = cp * 64 + ORD[substr(s, i + k, 1)] - 128
		if (!nonprintable(cp))
			out = out substr(s, i, len)
		else if (cp < 256)
			out = out sprintf("\\x%02x", cp)
		else if (cp < 65536)
			out = out sprintf("\\u%04x", cp)
		else
			out = out sprintf("\\U%08x", cp)
	}
	return out q
}

# Ends the current line of the head. On the first 60 lines every tag is
# judged; the first one that fails is kept in expr.
function endline(    e) {
	head = head cur "\n"
	nlines++
	if (nlines <= 60 && !failed) {
		e = spdx_expr(cur)
		if (found) {
			tagged = 1
			if (!spdx_ok(e)) {
				failed = 1
				expr = e
			}
		}
	}
	cur = ""
}

# Whether reading the head can stop: it is full, a tag has failed, or
# the 60 lines of tags are past in a file that has a tag (such a file is
# not judged by the notices).
function headdone() {
	return failed || (tagged && nlines >= 60)
}

# Appends one character to the head; returns 1 once the head is full.
function addchar(c) {
	if (c == "\n")
		endline()
	else
		cur = cur c
	return ++nch >= 6000
}

# Decodes one record (a line without its LF): an invalid UTF-8 sequence
# becomes U+FFFD, CR LF and CR become LF. Returns 1 once the head is full.
function decode(s,    n, i, b, c, need, lo, hi, k, ok) {
	n = length(s)
	if (s !~ SPECIAL) {
		if (nch + n >= 6000) {
			cur = cur substr(s, 1, 6000 - nch)
			nch = 6000
			return 1
		}
		cur = cur s
		nch += n
		return addchar("\n")
	}
	for (i = 1; i <= n; ) {
		c = substr(s, i, 1)
		b = ORD[c]
		if (b < 128) {
			i++
			if (b == 13) {
				if (addchar("\n"))
					return 1
				if (i > n)
					return 0	# CR LF
				continue
			}
			if (b == 11 || b == 12 || b == 28 || b == 29 || b == 30)
				c = "\n"
			if (addchar(c))
				return 1
			continue
		}
		need = 0
		lo = 128
		hi = 191
		if (b >= 194 && b <= 223)
			need = 1
		else if (b >= 224 && b <= 239) {
			need = 2
			if (b == 224) lo = 160
			if (b == 237) hi = 159
		} else if (b >= 240 && b <= 244) {
			need = 3
			if (b == 240) lo = 144
			if (b == 244) hi = 143
		}
		ok = need > 0
		for (k = 1; k <= need; k++) {
			b = ORD[substr(s, i + k, 1)]
			if (b < lo || b > hi) {
				ok = 0
				break
			}
			lo = 128
			hi = 191
		}
		if (ok) {
			c = substr(s, i, need + 1)
			i += need + 1
			if (c == "\302\205" || c == "\342\200\250" ||
			    c == "\342\200\251")
				c = "\n"
		} else {
			# One replacement character for the maximal invalid
			# subpart (at least the lead byte). A lone 0xC0 byte
			# stands for a NUL (see readhead) and is kept.
			if (need > 0 || c != "\300" || !NUL)
				c = "\357\277\275"
			i += k > 1 ? k : 1
		}
		if (addchar(c))
			return 1
	}
	return addchar("\n")
}

# Reads the head of file f; returns -1 if it cannot be read. Not every
# awk keeps a NUL byte in a record, so unless the scan below has shown
# that no file holds one (NUL is set otherwise), tr turns each NUL into
# 0xC0 and each 0xC0 into 0xC1. Both bytes
# are always a single invalid UTF-8 byte, so 0xC0 then stands only for
# a NUL, which is likewise one character, neither white space nor a
# line break.
function readhead(f,    s, st, q, cmd) {
	head = cur = ""
	nch = nlines = tagged = failed = 0
	expr = ""
	if (NUL) {
		q = f
		gsub(/\047/, "\047\"\047\"\047", q)
		cmd = "tr \047\\000\\300\047 \047\\300\\301\047 < \047" q "\047"
		while ((st = (cmd | getline s)) > 0) {
			if (decode(s) || headdone())
				break
		}
		close(cmd)
	} else {
		while ((st = (getline s < f)) > 0) {
			if (decode(s) || headdone())
				break
		}
		close(f)
	}
	if (st < 0)
		return -1
	if (cur != "" && !headdone())
		endline()
	return 0
}

BEGIN {
	for (i = 1; i < 256; i++)
		ORD[sprintf("%c", i)] = i
	TAG = "SPDX-License-Identifier:"
	MIT_NOTICE = "Permission is hereby granted, free of charge"
	HPND_NOTICE = "Permission to use, copy, modify, distribute, and sell"
	WSANY = ws_alt()
	LEAD = "^(" WSANY ")+"
	TRAIL = "(" WSANY ")+$"
	LASTWS = "(" WSANY ")$"
	SPECIAL = "[\200-\377\013\014\r\034\035\036]"
	NUL = ENVIRON["CL_NUL"] == 1
	MAXDEPTH = 32
	if (ENVIRON["CL_MODE"] == "xargs") {
		# Each path of the names, every character escaped for xargs,
		# after /dev/null so that cat never reads standard input.
		root = ENVIRON["CL_ROOT"]
		print "/dev/null"
		while ((getline line) > 0) {
			if (substr(line, 1, 1) != "f")
				continue
			s = root "/" substr(line, 2)
			out = ""
			for (i = 1; i <= length(s); i++)
				out = out "\\" substr(s, i, 1)
			print out
		}
		exit 0
	}
	if (ENVIRON["CL_MODE"] == "list") {
		# Lists the names: "f" and the name for each, then "." at the
		# end or "e" if the list cannot be read. Lines end at LF,
		# CR LF and CR; leading and trailing white space is dropped.
		list = ENVIRON["CL_LIST"]
		while ((st = (getline line < list)) > 0) {
			m = split(line, part, "\r")
			for (j = 1; j <= m; j++) {
				rel = strip(part[j])
				if (rel != "")
					print "f" rel
			}
		}
		print (st < 0 ? "e" : ".")
		exit 0
	}
	# Checks the names; "u" marks a name that is not a readable file.
	root = ENVIRON["CL_ROOT"]
	n = bad = 0
	while ((getline line) > 0) {
		kind = substr(line, 1, 1)
		rel = substr(line, 2)
		if (kind == ".") {
			print "check-licences: " n " files, " bad " refused"
			exit bad ? 1 : 0
		}
		if (kind != "f" && kind != "u" && kind != "x" && kind != "d")
			break
		n++
		if (kind == "x")
			continue
		if (kind == "d") {
			# A recorded exception whose bytes changed: the
			# SHA-256 (64 hex digits) comes before the name.
			print "check-licences: " substr(rel, 65) \
			    ": recorded exception, but the file changed" \
			    " (sha256 " substr(rel, 1, 64) ")"
			bad++
			continue
		}
		path = root "/" rel
		if (kind == "u" || readhead(path) < 0) {
			print "check-licences: " rel ": cannot read " path
			bad++
		} else if (tagged) {
			if (failed) {
				print "check-licences: " rel ": SPDX " \
				    pyrepr(expr) " is not MIT-compatible"
				bad++
			}
		} else if (!index(head, MIT_NOTICE) &&
		    !index(head, HPND_NOTICE)) {
			print "check-licences: " rel \
			    ": no SPDX tag and no MIT/HPND notice"
			bad++
		}
	}
	print "check-licences: cannot read " ENVIRON["CL_LIST"] > "/dev/stderr"
	exit 1
}'

# The names, as "f" and the name per line and then "." (or "e" if the
# list cannot be read).
root=$1 list=$2
# A directory is not a list. What reading one gives depends on the awk.
if [ -d "$list" ]; then
	echo "check-licences: $list is a directory, not a list of paths" >&2
	exit 1
fi
names=$(CL_LIST=$list CL_MODE=list "$AWK" "$prog") || exit 1
# Every file is read through tr, which is safe with NUL bytes but costs a
# process per file, unless a scan of all the files has positively shown
# that none holds a NUL. The scan is one pipeline: xargs runs cat on every
# path (each character escaped, after "--" so that no path is taken for
# an option) and last on a marker file that holds exactly one NUL; tr
# keeps the NUL bytes; wc counts them. It has shown that there is no NUL
# only if xargs (and so every cat), tr and wc exited 0 and the count is
# exactly 1, the marker's: a scan that stopped early, read nothing or
# lost a tool never reached the marker or reports a failure. Anything
# else keeps the safe path, which costs time and cannot accept wrongly.
nul=1
scan=$(mktemp -d "${TMPDIR:-/tmp}/check-licences.XXXXXX" 2>/dev/null) || scan=
if [ -n "$scan" ]; then
	trap 'rm -rf "$scan"' EXIT
	trap 'exit 1' HUP INT TERM
	if printf '\000' > "$scan/marker" &&
	    printf '%s\n' "$names" |
	    CL_ROOT=$root CL_MODE=xargs "$AWK" "$prog" > "$scan/paths" &&
	    printf '%s\n' "$scan/marker" | sed 's/./\\&/g' >> "$scan/paths"; then
		st=$({ { xargs cat -- < "$scan/paths" 2>/dev/null; echo "x$?" >&3; } |
		    { tr -cd '\000'; echo "t$?" >&3; } |
		    wc -c > "$scan/count"; echo "w$?" >&3; } 3>&1)
		st=$(printf '%s\n' "$st" | sort | tr '\n' ' ')
		n=$(cat "$scan/count" 2>/dev/null) || n=
		# shellcheck disable=SC2086
		n=$(echo $n)
		if [ "$st" = "t0 w0 x0 " ] && [ "$n" = 1 ]; then
			nul=0
		fi
	fi
fi
sha256() {
	if command -v digest >/dev/null 2>&1; then
		digest -a sha256 "$1"
	elif command -v sha256sum >/dev/null 2>&1; then
		sha256sum < "$1" | "$AWK" '{ print $1 }'
	else
		shasum -a 256 < "$1" | "$AWK" '{ print $1 }'
	fi
}
# The shell tests each name, so that awk never opens a directory, and
# marks a recorded exception "x" (the reviewed bytes) or "d" and the
# SHA-256 (changed bytes).
set -f
IFS='
'
marked=
for l in $names; do
	case $l in
	f*)
		p=$root/${l#f}
		if [ -d "$p" ] || [ ! -r "$p" ]; then
			l=u${l#f}
		else
			for e in $EXCEPTIONS; do
				[ "${l#f}" = "${e%% *}" ] || continue
				h=$(sha256 "$p") || h=unreadable
				if [ "$h" = "${e##* }" ]; then
					l=x${l#f}
				else
					l=d$h${l#f}
				fi
			done
		fi
		;;
	esac
	marked=$marked$l$IFS
done
printf '%s' "$marked" |
    CL_ROOT=$root CL_LIST=$list CL_NUL=$nul CL_MODE=check "$AWK" "$prog"
