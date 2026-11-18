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

one() {
	# $1: file, $2: expected exit status, $3: expected refusal or "".
	printf '%s\n' "$1" > "$tmp/list"
	run "$tmp/list"
	if [ -n "$3" ]; then
		expect "$1" "$2" "check-licences: $1: $3
check-licences: 1 files, 1 refused"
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


# The list on standard input, as prepare-sources.sh passes it.
set +e
out=$(printf 'mit.c\nor.c\nnotice-hpnd.c\n' | sh "$check" "$t" /dev/fd/0)
st=$?
set -e
expect 'list on /dev/fd/0' 0 'check-licences: 3 files, 0 refused'

# An unreadable list fails without a summary.
run "$tmp/no-such-list"
expect 'missing list' 1 ''
