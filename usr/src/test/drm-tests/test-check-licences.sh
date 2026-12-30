#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
#
# Host regression tests for the Linux licence check (check-licences.sh).
#
# Builds a small tree of fixture files and asserts, for each, the verdict,
# the printed line and the exit status. Everything lives in one mktemp -d
# directory, removed at exit.

set -eu
LC_ALL=C
export LC_ALL

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/../../../.." && pwd -P)
check=$repo/usr/src/uts/intel/io/i915n/check-licences.sh
[ -r "$check" ] || { echo "FAIL: cannot read $check" >&2; exit 1; }

# The fixtures need a POSIX awk; on illumos that is nawk.
AWK=awk
if command -v nawk >/dev/null 2>&1; then
	AWK=nawk
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/check-licences-test-XXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

fail() {
	echo "FAIL: $*" >&2
	exit 1
}

t=$tmp/tree
mkdir "$t"

# n lines of filler, each ending in LF.
filler() {
	"$AWK" -v n="$1" 'BEGIN { for (i = 0; i < n; i++) print "/* filler */" }'
}

# n bytes of "x" without a line break.
xs() {
	"$AWK" -v n="$1" 'BEGIN { for (i = 0; i < n; i++) printf "x" }'
}

MIT_NOTICE='Permission is hereby granted, free of charge'
HPND_NOTICE='Permission to use, copy, modify, distribute, and sell this software'

printf '// SPDX-License-Identifier: MIT\nint a;\n' > "$t/mit.c"
printf '/* SPDX-License-Identifier: GPL-2.0 OR MIT */\n' > "$t/or.c"
printf '/* SPDX-License-Identifier: (GPL-2.0 OR MIT) */\n' > "$t/paren.h"
printf '// SPDX-License-Identifier: GPL-2.0-only\n' > "$t/gpl-only.c"
printf '/* SPDX-License-Identifier: GPL-2.0 AND MIT */\n' > "$t/and.c"
printf '/* SPDX-License-Identifier: GPL-2.0 WITH Linux-syscall-note */\n' > "$t/with.h"
printf "// SPDX-License-Identifier: (GPL-2.0 WITH Linux-syscall-note) OR MIT\n" > "$t/with-or-mit.h"
printf "// SPDX-License-Identifier: GPL-2.0 WITH OR MIT\n" > "$t/with-missing-exception.h"
printf '/* SPDX-License-Identifier: MIT*/\n' > "$t/closed.c"
printf '/* SPDX-License-Identifier:  GPL-2.0 \t*/  \n' > "$t/closed-gpl.c"
printf '/*\n * Copyright\n *\n * %s\n */\n' "$MIT_NOTICE" > "$t/notice-mit.c"
printf '/*\n * Copyright\n *\n * %s\n */\n' "$HPND_NOTICE" > "$t/notice-hpnd.c"
printf '/* Copyright 2026 */\nint x;\n' > "$t/none.c"
: > "$t/empty.c"
# The tag counts only on the first 60 lines.
{ filler 59; printf '// SPDX-License-Identifier: MIT\n'; } > "$t/line60.c"
{ filler 60; printf '// SPDX-License-Identifier: MIT\n'; } > "$t/line61.c"
{ filler 60; printf '// SPDX-License-Identifier: GPL-2.0\n * %s\n' \
    "$MIT_NOTICE"; } > "$t/line61-notice.c"
# CR LF, a lone CR and a form feed each end one line.
printf '// SPDX-License-Identifier: GPL-2.0-only\r\nint a;\r\n' > "$t/crlf.c"
{ filler 59 | "$AWK" '{ printf "%s\r\n", $0 }'; printf '// SPDX-License-Identifier: MIT\r\n'; } > "$t/crlf-line60.c"
{ filler 60 | tr '\n' '\r'; printf '// SPDX-License-Identifier: MIT\r'; } > "$t/cr-line61.c"
{ filler 59 | tr '\n' '\f'; printf '// SPDX-License-Identifier: MIT\n'; } > "$t/ff-line60.c"
{ filler 60 | tr '\n' '\f'; printf '// SPDX-License-Identifier: MIT\n'; } > "$t/ff-line61.c"
# The head is 6000 characters, not bytes: 100 two-byte characters
# (U+00A9) before the notice, which ends on character 6000 or 6001.
notice_at() {
	printf '/* \302\251'
	"$AWK" 'BEGIN { for (i = 0; i < 99; i++) printf "\302\251" }'
	xs $(($1 - 103 - ${#MIT_NOTICE}))
	printf '%s */\n' "$MIT_NOTICE"
}
notice_at 6000 > "$t/utf8-6000.c"
notice_at 6001 > "$t/utf8-6001.c"
# CR LF is one character of the head: 100 CR LF lines before the notice.
crlf_notice_at() {
	"$AWK" 'BEGIN { for (i = 0; i < 100; i++) printf "\r\n" }'
	xs $(($1 - 100 - ${#MIT_NOTICE}))
	printf '%s */\n' "$MIT_NOTICE"
}
crlf_notice_at 6000 > "$t/crlf-6000.c"
crlf_notice_at 6001 > "$t/crlf-6001.c"
# A tag cut by the end of the head.
{ printf '/* '; xs 5958; printf ' SPDX-License-Identifier: GPL-2.0 OR MIT */\n'; } > "$t/cut.c"
# Quoting of the expression in the message.
printf "// SPDX-License-Identifier: it's\n" > "$t/quote.c"
printf '// SPDX-License-Identifier: a\\b\n' > "$t/backslash.c"
# A NUL is one character, not white space.
printf '// SPDX-License-Identifier: MIT\000 AND GPL-2.0\n' > "$t/nul.c"
# An invalid byte is one replacement character (U+FFFD); 0xC0 also with
# a NUL elsewhere in the list.
printf '// SPDX-License-Identifier: GPL\300x\n' > "$t/c0.c"
printf "// SPDX-License-Identifier: MIT\n" > "$t/it's.c"
mkdir "$t/dir.c"
# Accepted by the script this one replaced and refused now: a lowercase
# AND, two identifiers without an operator, and a failing second tag
# after an accepted first one.
printf '// SPDX-License-Identifier: GPL-2.0 and MIT\n' > "$t/weak-lowercase.c"
printf '// SPDX-License-Identifier: GPL-2.0 MIT\n' > "$t/weak-no-operator.c"
printf '// SPDX-License-Identifier: MIT\n// SPDX-License-Identifier: GPL-2.0-only\n' > "$t/weak-second-tag.c"
# Operators in all upper or all lower case; mixed case is no operator.
printf '/* SPDX-License-Identifier: GPL-2.0 or MIT */\n' > "$t/op-lower-or.c"
printf '/* SPDX-License-Identifier: GPL-2.0 with Linux-syscall-note */\n' > "$t/op-lower-with.c"
printf '/* SPDX-License-Identifier: GPL-2.0 Or MIT */\n' > "$t/op-mixed-or.c"
printf '/* SPDX-License-Identifier: GPL-2.0 oR MIT */\n' > "$t/op-mixed-or2.c"
printf '/* SPDX-License-Identifier: MIT And GPL-2.0 */\n' > "$t/op-mixed-and.c"
# The expression must parse.
printf '// SPDX-License-Identifier: MIT OR\n' > "$t/parse-dangling.c"
printf '// SPDX-License-Identifier: OR MIT\n' > "$t/parse-leading.c"
printf '// SPDX-License-Identifier: GPL-2.0 OR OR MIT\n' > "$t/parse-double.c"
printf '// SPDX-License-Identifier: (MIT\n' > "$t/parse-open.c"
printf '// SPDX-License-Identifier: MIT)\n' > "$t/parse-close.c"
printf '// SPDX-License-Identifier: ()\n' > "$t/parse-empty-paren.c"
printf '// SPDX-License-Identifier: MIT, GPL-2.0\n' > "$t/parse-comma.c"
printf '// SPDX-License-Identifier: ((GPL-2.0+ OR BSD-3-Clause) OR (MIT))\n' > "$t/parse-nested.c"
printf '// SPDX-License-Identifier: mit\n' > "$t/parse-lower-mit.c"
# A tag with nothing after its colon is an empty expression: refused
# alone, beside an accepted tag in either order, without a final newline,
# and before a notice that would pass a file without a tag.
printf 'SPDX-License-Identifier:\n' > "$t/empty-tag.c"
printf 'SPDX-License-Identifier: MIT\nSPDX-License-Identifier:\n' > "$t/empty-tag-after-mit.c"
printf 'SPDX-License-Identifier:\nSPDX-License-Identifier: MIT\n' > "$t/empty-tag-before-mit.c"
printf 'SPDX-License-Identifier: MIT\nSPDX-License-Identifier:' > "$t/empty-tag-no-newline.c"
printf 'SPDX-License-Identifier:\nPermission is hereby granted, free of charge\n' > "$t/empty-tag-notice.c"
# Every tag on the first 60 lines counts; the first failing one is named.
printf '// SPDX-License-Identifier: MIT\n// SPDX-License-Identifier: GPL-2.0 OR MIT\n' > "$t/tags-both-ok.c"
printf '// SPDX-License-Identifier: MIT\n// SPDX-License-Identifier: BSD-2-Clause OR MIT\n// SPDX-License-Identifier: GPL-2.0-only\n// SPDX-License-Identifier: Apache-2.0\n' > "$t/tags-second-fails.c"
{ printf '// SPDX-License-Identifier: MIT\n'; filler 59; printf '// SPDX-License-Identifier: GPL-2.0-only\n'; } > "$t/tags-line61.c"
{ printf '// SPDX-License-Identifier: MIT\n'; filler 58; printf '// SPDX-License-Identifier: GPL-2.0-only\n'; } > "$t/tags-line60.c"
# A tagged file is not judged by the notices.
printf '// SPDX-License-Identifier: GPL-2.0\n * %s\n' "$MIT_NOTICE" > "$t/tags-notice.c"
# The header line of three unmodified upstream headers.
printf '/* SPDX-License-Identifier: GPL-2.0 or MIT */\n' > "$t/drm_client.h"
printf '/* SPDX-License-Identifier: GPL-2.0 or MIT */\n' > "$t/drm_client_event.h"
printf '/* SPDX-License-Identifier: GPL-2.0 or MIT */\n' > "$t/drm_panic.h"
# Each of these is refused, and a gate that did not check the part of
# the rule named first would accept it (or name the wrong tag): WITH
# after MIT; a mixed-case word as the last OR operand; an identifier
# that only starts with MIT; an identifier where the closing parenthesis
# should be; a character outside the identifier alphabet; a failing tag
# cut short by the end of the head after an accepted one; two failing
# tags on lines that end in a form feed, so in one record, where the
# first one is named.
printf 'SPDX-License-Identifier: MIT with GPL\n' > "$t/rev-with-after-mit.c"
printf 'SPDX-License-Identifier: MIT OR And\n' > "$t/rev-mixed-last.c"
printf 'SPDX-License-Identifier: MITx\n' > "$t/rev-mit-prefix.c"
printf 'SPDX-License-Identifier: (MIT GPL\n' > "$t/rev-unclosed.c"
printf 'SPDX-License-Identifier: MIT OR GPL/AND\n' > "$t/rev-slash.c"
{ printf 'SPDX-License-Identifier: MIT\n'; xs 5943; printf 'SPDX-License-Identifier: GPL\n'; } > "$t/rev-cut-after-ok.c"
printf 'SPDX-License-Identifier: MIT\nSPDX-License-Identifier: GPL\fSPDX-License-Identifier: Apache-2.0\n' > "$t/rev-two-failing.c"
# Parentheses nest at most 32 deep. Deeper is not parsed, also in an
# expression long enough to fill the head, which must give the normal
# refusal and not exhaust the awk.
rep() {
	"$AWK" -v c="$1" -v n="$2" 'BEGIN { for (i = 0; i < n; i++) printf "%s", c }'
}
printf 'SPDX-License-Identifier: %sMIT%s\n' "$(rep '(' 32)" "$(rep ')' 32)" > "$t/depth-32.c"
printf 'SPDX-License-Identifier: %sMIT%s\n' "$(rep '(' 33)" "$(rep ')' 33)" > "$t/depth-33.c"
printf 'SPDX-License-Identifier: %sGPL OR (MIT)%s\n' "$(rep '(' 31)" "$(rep ')' 31)" > "$t/depth-32-inner.c"
printf 'SPDX-License-Identifier: %sMIT%s\n' "$(rep '(' 3000)" "$(rep ')' 3000)" > "$t/depth-3000.c"
printf 'SPDX-License-Identifier: %s\n' "$(rep '(' 6000)" > "$t/depth-open.c"

# Runs the check on the list in file $1; sets out and st.
run() {
	set +e
	out=$(sh "$check" "$t" "$1" 2> "$tmp/err")
	st=$?
	set -e
}

expect() {
	# $1: name, $2: expected exit status, $3: expected output.
	[ "$st" = "$2" ] || fail "$1: exit status $st, expected $2"
	[ "$out" = "$3" ] || fail "$1: output
$out
expected
$3"
	echo "PASS $1"
}

# The names and the refusal lines of every single-file case, for the run
# of them all as one list further down.
: > "$tmp/all-list"
: > "$tmp/all-expected"
nall=0
nbad=0

one() {
	# $1: file, $2: expected exit status, $3: expected refusal or "".
	printf '%s\n' "$1" > "$tmp/list"
	run "$tmp/list"
	printf '%s\n' "$1" >> "$tmp/all-list"
	nall=$((nall + 1))
	if [ -n "$3" ]; then
		expect "$1" "$2" "check-licences: $1: $3
check-licences: 1 files, 1 refused"
		printf '%s\n' "check-licences: $1: $3" >> "$tmp/all-expected"
		nbad=$((nbad + 1))
	else
		expect "$1" "$2" "check-licences: 1 files, 0 refused"
	fi
}

nosp='no SPDX tag and no MIT/HPND notice'
one mit.c 0 ''
one or.c 0 ''
one paren.h 0 ''
one gpl-only.c 1 "SPDX 'GPL-2.0-only' is not MIT-compatible"
one and.c 1 "SPDX 'GPL-2.0 AND MIT' is not MIT-compatible"
one with.h 1 "SPDX 'GPL-2.0 WITH Linux-syscall-note' is not MIT-compatible"
one with-or-mit.h 0 ''
one with-missing-exception.h 1 "SPDX 'GPL-2.0 WITH OR MIT' is not MIT-compatible"
one closed.c 0 ''
one closed-gpl.c 1 "SPDX 'GPL-2.0' is not MIT-compatible"
one notice-mit.c 0 ''
one notice-hpnd.c 0 ''
one none.c 1 "$nosp"
one empty.c 1 "$nosp"
one line60.c 0 ''
one line61.c 1 "$nosp"
one line61-notice.c 0 ''
one crlf.c 1 "SPDX 'GPL-2.0-only' is not MIT-compatible"
one crlf-line60.c 0 ''
one cr-line61.c 1 "$nosp"
one ff-line60.c 0 ''
one ff-line61.c 1 "$nosp"
one utf8-6000.c 0 ''
one utf8-6001.c 1 "$nosp"
one crlf-6000.c 0 ''
one crlf-6001.c 1 "$nosp"
one cut.c 1 "SPDX 'GPL-2.0 OR MI' is not MIT-compatible"
one quote.c 1 "SPDX \"it's\" is not MIT-compatible"
one backslash.c 1 "SPDX 'a\\\\b' is not MIT-compatible"
one nul.c 1 "SPDX 'MIT\\x00 AND GPL-2.0' is not MIT-compatible"
one c0.c 1 "SPDX 'GPL$(printf "\357\277\275")x' is not MIT-compatible"
one "it's.c" 0 ''
one missing.c 1 "cannot read $t/missing.c"
one dir.c 1 "cannot read $t/dir.c"
one weak-lowercase.c 1 "SPDX 'GPL-2.0 and MIT' is not MIT-compatible"
one weak-no-operator.c 1 "SPDX 'GPL-2.0 MIT' is not MIT-compatible"
one weak-second-tag.c 1 "SPDX 'GPL-2.0-only' is not MIT-compatible"
one op-lower-or.c 0 ''
one op-lower-with.c 1 "SPDX 'GPL-2.0 with Linux-syscall-note' is not MIT-compatible"
one op-mixed-or.c 1 "SPDX 'GPL-2.0 Or MIT' is not MIT-compatible"
one op-mixed-or2.c 1 "SPDX 'GPL-2.0 oR MIT' is not MIT-compatible"
one op-mixed-and.c 1 "SPDX 'MIT And GPL-2.0' is not MIT-compatible"
one parse-dangling.c 1 "SPDX 'MIT OR' is not MIT-compatible"
one parse-leading.c 1 "SPDX 'OR MIT' is not MIT-compatible"
one parse-double.c 1 "SPDX 'GPL-2.0 OR OR MIT' is not MIT-compatible"
one parse-open.c 1 "SPDX '(MIT' is not MIT-compatible"
one parse-close.c 1 "SPDX 'MIT)' is not MIT-compatible"
one parse-empty-paren.c 1 "SPDX '()' is not MIT-compatible"
one parse-comma.c 1 "SPDX 'MIT, GPL-2.0' is not MIT-compatible"
one parse-nested.c 0 ''
one parse-lower-mit.c 1 "SPDX 'mit' is not MIT-compatible"
one empty-tag.c 1 "SPDX '' is not MIT-compatible"
one empty-tag-after-mit.c 1 "SPDX '' is not MIT-compatible"
one empty-tag-before-mit.c 1 "SPDX '' is not MIT-compatible"
one empty-tag-no-newline.c 1 "SPDX '' is not MIT-compatible"
one empty-tag-notice.c 1 "SPDX '' is not MIT-compatible"
one tags-both-ok.c 0 ''
one tags-second-fails.c 1 "SPDX 'GPL-2.0-only' is not MIT-compatible"
one tags-line61.c 0 ''
one tags-line60.c 1 "SPDX 'GPL-2.0-only' is not MIT-compatible"
one tags-notice.c 1 "SPDX 'GPL-2.0' is not MIT-compatible"
one drm_client.h 0 ''
one drm_client_event.h 0 ''
one drm_panic.h 0 ''
one rev-with-after-mit.c 1 "SPDX 'MIT with GPL' is not MIT-compatible"
one rev-mixed-last.c 1 "SPDX 'MIT OR And' is not MIT-compatible"
one rev-mit-prefix.c 1 "SPDX 'MITx' is not MIT-compatible"
one rev-unclosed.c 1 "SPDX '(MIT GPL' is not MIT-compatible"
one rev-slash.c 1 "SPDX 'MIT OR GPL/AND' is not MIT-compatible"
one rev-cut-after-ok.c 1 "SPDX 'GPL' is not MIT-compatible"
one rev-two-failing.c 1 "SPDX 'GPL' is not MIT-compatible"
one depth-32.c 0 ''
one depth-32-inner.c 0 ''
one depth-33.c 1 "SPDX '$(rep '(' 33)MIT$(rep ')' 33)' is not MIT-compatible"
# The head ends after 6000 characters, so 2972 of the closing parentheses.
one depth-3000.c 1 "SPDX '$(rep '(' 3000)MIT$(rep ')' 2972)' is not MIT-compatible"
one depth-open.c 1 "SPDX '$(rep '(' 5975)' is not MIT-compatible"

# Every case above again, as one list. nul.c is in it, so every file is
# read the way files are read when one of them holds a NUL, and the
# verdicts must be the same.
run "$tmp/all-list"
expect 'all cases as one list' 1 "$(cat "$tmp/all-expected")
check-licences: $nall files, $nbad refused"

# Blank and white-space lines in the list are skipped and not counted;
# the list may be a CR LF file.
printf 'mit.c\n\n   \ngpl-only.c\r\n\r\n or.c \n' > "$tmp/list"
run "$tmp/list"
expect 'blank list lines' 1 "check-licences: gpl-only.c: SPDX 'GPL-2.0-only' is not MIT-compatible
check-licences: 3 files, 1 refused"

printf 'c0.c\nnul.c\nmit.c\n' > "$tmp/list"
run "$tmp/list"
expect 'list with a NUL file' 1 "check-licences: c0.c: SPDX 'GPL$(printf "\357\277\275")x' is not MIT-compatible
check-licences: nul.c: SPDX 'MIT\\x00 AND GPL-2.0' is not MIT-compatible
check-licences: 3 files, 2 refused"


# The fast way of reading files is allowed only by a scan that has shown
# that no file holds a NUL. With a tool of that scan replaced by one that
# fails, reads nothing, stops early or reports no NUL, the NUL in nul.c
# must still be seen: an awk that cuts a line at a NUL would otherwise
# read "MIT" and accept the file.
real_xargs=$(command -v xargs)
real_tr=$(command -v tr)
printf 'mit.c\nnul.c\n' > "$tmp/list"
nulmsg="check-licences: nul.c: SPDX 'MIT\\x00 AND GPL-2.0' is not MIT-compatible
check-licences: 2 files, 1 refused"
nstub=0
stub() {
	# $1: case name, $2: tool to replace, $3: its replacement's body.
	nstub=$((nstub + 1))
	mkdir "$tmp/stub$nstub"
	printf '#!/bin/sh\n%s\n' "$3" > "$tmp/stub$nstub/$2"
	chmod 755 "$tmp/stub$nstub/$2"
	set +e
	out=$(PATH="$tmp/stub$nstub:$PATH" sh "$check" "$t" "$tmp/list" 2> "$tmp/err")
	st=$?
	set -e
	expect "$1" 1 "$nulmsg"
}
stub 'scan: xargs fails' xargs 'exit 1'
stub 'scan: xargs reads nothing' xargs 'cat > /dev/null'
stub 'scan: xargs stops early' xargs "head -2 | \"$real_xargs\" \"\$@\""
stub 'scan: tr reports no NUL' tr "case \"\$1\" in -cd) cat > /dev/null; exit 0;; esac
exec \"$real_tr\" \"\$@\""
stub 'scan: wc counts nothing' wc 'cat > /dev/null; echo 0'

# A tree whose name starts with "-" is not taken for an option.
mkdir "$tmp/-tree"
cp "$t/mit.c" "$t/nul.c" "$tmp/-tree/"
set +e
out=$(cd "$tmp" && sh "$check" -tree "$tmp/list" 2> "$tmp/err")
st=$?
set -e
expect 'tree name starting with a dash' 1 "$nulmsg"

# A directory given as the list is refused, with nothing on standard output.
run "$t"
expect 'list is a directory' 1 ''
grep 'is a directory' "$tmp/err" > /dev/null || fail 'list is a directory: no message'

# The list on standard input, as prepare-sources.sh passes it.
set +e
out=$(printf 'mit.c\nor.c\nnotice-hpnd.c\n' | sh "$check" "$t" /dev/fd/0)
st=$?
set -e
expect 'list on /dev/fd/0' 0 'check-licences: 3 files, 0 refused'

# A recorded exception passes with exactly its reviewed bytes (the
# vendored file) and is refused, with the SHA-256, after any change.
exc=drivers/gpu/drm/amd/display/modules/inc/mod_power.h
mkdir -p "$tmp/exc/${exc%/*}"
cp "$repo/usr/src/contrib/linux/$exc" "$tmp/exc/$exc"
printf '%s\nmit.c\n' "$exc" > "$tmp/exc-list"
cp "$t/mit.c" "$tmp/exc/"
set +e
out=$(sh "$check" "$tmp/exc" "$tmp/exc-list" 2> "$tmp/err")
st=$?
set -e
expect 'recorded exception, reviewed bytes' 0 'check-licences: 2 files, 0 refused'
printf '\n' >> "$tmp/exc/$exc"
h=$(if command -v digest >/dev/null 2>&1; then digest -a sha256 "$tmp/exc/$exc";
    else sha256sum < "$tmp/exc/$exc" | "$AWK" '{ print $1 }'; fi)
set +e
out=$(sh "$check" "$tmp/exc" "$tmp/exc-list" 2> "$tmp/err")
st=$?
set -e
expect 'recorded exception, changed bytes' 1 "check-licences: $exc: recorded exception, but the file changed (sha256 $h)
check-licences: 2 files, 1 refused"

# An unreadable list fails without a summary.
run "$tmp/no-such-list"
expect 'missing list' 1 ''
