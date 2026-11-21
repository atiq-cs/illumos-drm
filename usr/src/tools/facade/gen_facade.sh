#!/bin/sh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Generates the derived files of the DRM facade from the bindgen output.
#
#   gen_facade.sh <repository root>
#
# Input: usr/src/uts/common/io/drm/drm-facade-sys/src/bindings.rs (bindgen
# of the facade headers, usr/src/uts/common/drm/*.h, which are read too
# for the C spelling of each structure). Output:
#
#   usr/src/uts/common/io/drm/drm_core/drm_core.mapfile
#       symbol scope of misc/drm_core (ld -B reduce): _init, _fini, _info
#       and every facade function and variable global, the rest local
#   usr/src/uts/common/drm/drm_facade.mapfile
#       the same symbols as EXTERN, for drivers linked with -z defs
#   usr/src/tools/facade/facade_layout.c
#       prints every facade structure's size and every named field's
#       offset (gcc on illumos)
#   usr/src/tools/xtask/src/facade_table.rs
#       the same lines from the Rust definitions (rustfmt it afterwards)
#
# and prints "facade: N functions, N variables, N structures, N offsets".
#
# Symbols: every "pub fn NAME(" and "pub static [mut ]NAME:" inside an
# 'unsafe extern "C" {' block (which ends at the first line starting with
# "}"), sorted by byte value without duplicates; the summary counts every
# occurrence. Structures: a '#[repr(C...)]' line, at most one '#[derive...]'
# line and a "pub struct|union NAME {" line; the body ends at the first
# line starting with "}", and its fields are the lines of four spaces,
# an optional "pub ", NAME and ":". Structures keep their order of first
# appearance in bindings.rs. Left out: unions, kmutex_t, names starting
# with "_" or containing "__bindgen", and bindgen's opaque types (a field
# _unused or _address). Members of anonymous types are followed: a named
# member of an anonymous structure type (drm_device.managed) as
# "managed.lock" in both languages, an anonymous union or structure
# member (dma_fence's lock and list unions) by its members' names in C
# and through bindgen's __bindgen_anon_N in Rust. bindgen's own helper
# fields (bindgen_union_field, _bindgen*) are left out. A field named
# after a Rust keyword (type_) is spelt without the underscore in C. A
# structure is "struct NAME" in C when a header has "struct NAME {",
# its typedef name otherwise.
#
# Identifiers are ASCII: a byte outside ASCII in a parsed line of
# bindings.rs (an extern block, a structure header or body), or right
# before a "struct NAME {" of a header, stops the generator. Every header
# must be readable; a failed read stops it before any output is written.
# CR LF and a lone CR in bindings.rs count as one line break. The
# attributes may span lines, as in the original. POSIX sh and awk in the
# C locale: nawk is used where it exists, since on illumos /usr/bin/awk
# may be the old awk (oawk), which has no functions or ENVIRON.
#
set -eu

if [ "$#" -ne 1 ]; then
	echo "usage: gen_facade.sh <repository root>" >&2
	exit 1
fi
ROOT=$1
AWK=awk
if command -v nawk >/dev/null 2>&1; then
	AWK=nawk
fi
LC_ALL=C
export LC_ALL

SRC=$ROOT/usr/src/uts/common/io/drm/drm-facade-sys/src/bindings.rs
HDRDIR=$ROOT/usr/src/uts/common/drm
CORE_MAP=$ROOT/usr/src/uts/common/io/drm/drm_core/drm_core.mapfile
FACADE_MAP=$ROOT/usr/src/uts/common/drm/drm_facade.mapfile
LAYOUT=$ROOT/usr/src/tools/facade/facade_layout.c
TABLE=$ROOT/usr/src/tools/xtask/src/facade_table.rs

if [ ! -f "$SRC" ] || [ ! -r "$SRC" ]; then
	echo "gen_facade: cannot read $SRC" >&2
	exit 1
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/gen_facade.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

prog='
function rtrim_cr(s) {
	if (substr(s, length(s)) == "\r")
		s = substr(s, 1, length(s) - 1)
	return s
}

# The symbols of one line of an extern block, into the pending lists.
function scan_block(s,    t, p, r) {
	ascii(s, "an extern block")
	t = s
	while ((p = index(t, "pub fn ")) > 0) {
		r = substr(t, p + 7)
		if (match(r, /^[A-Za-z0-9_]+[(]/)) {
			pf[++npf] = substr(r, 1, RLENGTH - 1)
			t = substr(r, RLENGTH + 1)
		} else
			t = substr(t, p + 1)
	}
	t = s
	while ((p = index(t, "pub static ")) > 0) {
		r = substr(t, p + 11)
		if (substr(r, 1, 4) == "mut " && match(substr(r, 5), /^[A-Za-z0-9_]+:/)) {
			pv[++npv] = substr(r, 5, RLENGTH - 1)
			t = substr(r, 4 + RLENGTH + 1)
		} else if (match(r, /^[A-Za-z0-9_]+:/)) {
			pv[++npv] = substr(r, 1, RLENGTH - 1)
			t = substr(r, RLENGTH + 1)
		} else
			t = substr(t, p + 1)
	}
}

# A block is counted once its closing line is seen.
function commit_block(    i) {
	for (i = 1; i <= npf; i++) {
		nfunc++
		sym[pf[i]] = 1
	}
	for (i = 1; i <= npv; i++) {
		nvar++
		sym[pv[i]] = 1
	}
	npf = npv = 0
}

# Whether line s ends a #[repr(C...)] attribute: the first "]" after a
# "#[repr(C" ends the line and follows ")". The attribute may span
# lines: RC carries a "#[repr(C" not yet closed by a "]" over line ends.
function repr_scan(s,    t, p, seg, r, ended) {
	ended = 0
	t = s
	while ((p = index(t, "]")) > 0) {
		seg = substr(t, 1, p - 1)
		r = RC || index(seg, "#[repr(C") > 0
		if (r && p == length(t) && substr(seg, length(seg)) == ")")
			ended = 1
		RC = 0
		t = substr(t, p + 1)
	}
	if (index(t, "#[repr(C") > 0)
		RC = 1
	return ended
}

# A "#[derive" attribute may span lines too; its first "]" must end a
# line. Returns 2 when line s holds that "]", 1 when it holds none.
function derive_scan(s,    p) {
	p = index(s, "]")
	if (p == 0)
		return 1
	return p == length(s) ? 2 : 0
}

# Stops on a byte outside ASCII in a parsed line (line i): identifiers
# are taken as ASCII, so such a line could be read differently.
function ascii(s, what) {
	if (s ~ NONASCII) {
		print "gen_facade: " src ":" i ": byte outside ASCII in " what \
		    "; identifiers must be ASCII" > "/dev/stderr"
		exit 1
	}
}

# A field line of a body, into the pending field list.
function field(s,    r, nm, rest) {
	ascii(s, "a structure body")
	if (substr(s, 1, 4) != "    ")
		return
	r = substr(s, 5)
	if (substr(r, 1, 4) == "pub " && match(substr(r, 5), /^[A-Za-z0-9_]+:/)) {
		nm = substr(r, 5, RLENGTH - 1)
		rest = substr(r, 5 + RLENGTH)
	} else if (match(r, /^[A-Za-z0-9_]+:/)) {
		nm = substr(r, 1, RLENGTH - 1)
		rest = substr(r, RLENGTH + 1)
	} else
		return
	if (substr(rest, 1, 1) == " ")
		rest = substr(rest, 2)
	while (substr(rest, length(rest)) == ",")
		rest = substr(rest, 1, length(rest) - 1)
	nbf++
	bf[nbf] = nm
	bt[nbf] = rest
}

function commit_type(    i) {
	if (!(bname in KIND))
		order[++ntypes] = bname
	KIND[bname] = bkind
	NFL[bname] = nbf
	for (i = 1; i <= nbf; i++) {
		FN[bname, i] = bf[i]
		FT[bname, i] = bt[i]
	}
	nbf = 0
}

# The anonymous type a field type names ("x__bindgen_ty_N", optionally
# as __BindgenUnionField<...>), or "".
function anon(ty,    s) {
	s = ty
	sub(WSL, "", s)
	sub(WST, "", s)
	if (substr(s, 1, 20) == "__BindgenUnionField<")
		s = substr(s, 21)
	if (substr(s, length(s)) == ">")
		s = substr(s, 1, length(s) - 1)
	if (s ~ /^[A-Za-z0-9_]+__bindgen_ty_[0-9]+$/)
		return s
	return ""
}

function expand(tn, cpre, rpre,    i, fl, g) {
	for (i = 1; i <= NFL[tn]; i++) {
		fl = FN[tn, i]
		if (fl == "bindgen_union_field" || substr(fl, 1, 8) == "_bindgen")
			continue
		g = anon(FT[tn, i])
		if (substr(fl, 1, 14) == "__bindgen_anon") {
			if (g != "" && (g in KIND))
				expand(g, cpre, rpre fl ".")
			continue
		}
		nout++
		OC[nout] = cpre fl
		OR[nout] = rpre fl
		if (g != "" && (g in KIND))
			expand(g, cpre fl ".", rpre fl ".")
	}
}

function ctype(n) {
	return (n in TAG) ? "struct " n : n
}

# "type_" -> "type" in every component.
function cname(cf,    n, parts, i, x, b, s) {
	n = split(cf, parts, "[.]")
	s = ""
	for (i = 1; i <= n; i++) {
		x = parts[i]
		b = substr(x, 1, length(x) - 1)
		if (substr(x, length(x)) == "_" && (b in KW))
			x = b
		s = (i == 1) ? x : s "." x
	}
	return s
}

BEGIN {
	src = ENVIRON["SRC"]
	tmp = ENVIRON["TMP"]
	WSL = "^[ \t\n\r\013\014\034\035\036\037]+"
	WST = "[ \t\n\r\013\014\034\035\036\037]+$"
	NONASCII = "[\200-\377]"
	nk = split("type as ref mod fn priv box move match loop self use where impl dyn final override virtual abstract become do macro typeof unsized yield try async await gen", kwl, " ")
	for (i = 1; i <= nk; i++)
		KW[kwl[i]] = 1

	# bindings.rs, with universal newlines.
	n = 0
	while ((r = (getline line < src)) > 0) {
		line = rtrim_cr(line)
		if (index(line, "\r") == 0) {
			L[++n] = line
			continue
		}
		m = split(line, crs, "\r")
		for (i = 1; i <= m; i++)
			L[++n] = crs[i]
	}
	if (r < 0) {
		print "gen_facade: cannot read " src > "/dev/stderr"
		exit 1
	}
	close(src)

	# The tagged structures of the headers (all of them, concatenated):
	# every "struct NAME {" not preceded by a word character.
	hdrs = ENVIRON["HDRS"]
	while ((r = (getline line < hdrs)) > 0) {
		t = line
		off = 0
		while ((p = index(t, "struct ")) > 0) {
			q = off + p
			rest = substr(line, q + 7)
			if (match(rest, /^[A-Za-z0-9_]+ [{]/)) {
				if (q > 1 && substr(line, q - 1, 1) ~ NONASCII) {
					print "gen_facade: byte outside ASCII before \"struct " \
					    substr(rest, 1, RLENGTH - 2) "\" in a header" > "/dev/stderr"
					exit 1
				}
				if (q == 1 || substr(line, q - 1, 1) !~ /[A-Za-z0-9_]/)
					TAG[substr(rest, 1, RLENGTH - 2)] = 1
			}
			t = substr(t, p + 1)
			off += p
		}
	}
	if (r < 0) {
		print "gen_facade: cannot read " hdrs > "/dev/stderr"
		exit 1
	}
	close(hdrs)

	# Extern blocks.
	inb = 0
	nfunc = nvar = npf = npv = 0
	opener = "unsafe extern \"C\" {"
	for (i = 1; i <= n; i++) {
		s = L[i]
		if (inb) {
			if (substr(s, 1, 1) != "}") {
				scan_block(s)
				continue
			}
			commit_block()
			inb = 0
			s = substr(s, 2)
		}
		p = index(s, opener)
		if (p > 0) {
			inb = 1
			scan_block(substr(s, p + length(opener)))
		}
	}
	# An unterminated block at the end counts nothing.

	# Structures and unions.
	# ra: the previous line ended a repr attribute; rd: it is inside a
	# derive attribute that began right after one; rb: it ended that
	# derive attribute. A "pub struct|union NAME {" line after ra or rb
	# opens a body.
	inbody = 0
	ra = rb = rd = RC = 0
	nbf = ntypes = 0
	for (i = 1; i <= n; i++) {
		s = L[i]
		if (inbody) {
			if (substr(s, 1, 1) != "}") {
				field(s)
				continue
			}
			commit_type()
			inbody = 0
			s = substr(s, 2)
			RC = 0
			ra = repr_scan(s)
			rb = rd = 0
			continue
		}
		if ((ra || rb) && s ~ /^pub (struct|union) /)
			ascii(s, "a structure header")
		if ((ra || rb) && match(s, /^pub (struct|union) [A-Za-z0-9_]+ [{]/)) {
			hd = substr(s, 1, RLENGTH)
			rest = substr(s, RLENGTH + 1)
			bkind = (substr(hd, 5, 6) == "struct") ? "struct" : "union"
			bname = substr(hd, length(bkind) + 6)
			bname = substr(bname, 1, length(bname) - 2)
			nbf = 0
			inbody = 1
			ra = rb = rd = RC = 0
			field(rest)
			continue
		}
		d = 0
		if (ra && substr(s, 1, 8) == "#[derive")
			d = derive_scan(s)
		if (rd && d == 0)
			d = derive_scan(s)
		ra = repr_scan(s)
		rd = d == 1
		rb = d == 2
	}
	# An unterminated body at the end defines nothing.

	# Symbols, sorted by byte value.
	ns = 0
	for (k in sym)
		ss[++ns] = k ""
	for (i = 2; i <= ns; i++) {
		v = ss[i]
		for (j = i - 1; j >= 1 && (ss[j] "") > (v ""); j--)
			ss[j + 1] = ss[j]
		ss[j + 1] = v
	}
	for (i = 1; i <= ns; i++) {
		printf "\t\t%s;\n", ss[i] > (tmp "/core")
		printf "\t\t%s\t{ FLAGS = EXTERN };\n", ss[i] > (tmp "/facade")
	}
	printf "" > (tmp "/core")
	printf "" > (tmp "/facade")

	nsz = noff = 0
	printf "" > (tmp "/c")
	printf "" > (tmp "/r")
	for (t = 1; t <= ntypes; t++) {
		name = order[t]
		skip = 0
		for (i = 1; i <= NFL[name]; i++)
			if (FN[name, i] == "_unused" || FN[name, i] == "_address")
				skip = 1
		if (skip || index(name, "__bindgen") > 0 || substr(name, 1, 1) == "_")
			continue
		if (KIND[name] == "union" || name == "kmutex_t")
			continue
		nout = 0
		expand(name, "", "")
		ct = ctype(name)
		printf "\tSZ(\"%s\", %s);\n", name, ct > (tmp "/c")
		printf "        format!(\"size %s {}\", size_of::<f::%s>()),\n", name, name > (tmp "/r")
		nsz++
		for (i = 1; i <= nout; i++) {
			cf = cname(OC[i])
			printf "\tOFF(\"%s\", %s, %s);\n", name, ct, cf > (tmp "/c")
			printf "        format!(\"offset %s.%s {}\", offset_of!(f::%s, %s)),\n", name, cf, name, OR[i] > (tmp "/r")
			noff++
		}
	}
	printf "facade: %d functions, %d variables, %d structures, %d offsets\n", nfunc, nvar, nsz, noff > (tmp "/summary")
	exit 0
}
'

# Every header must be readable, as for the original: a failed read
# stops here, before any output is written.
: > "$TMP/headers"
for h in "$HDRDIR"/*.h; do
	if [ ! -e "$h" ] && [ ! -L "$h" ]; then
		continue
	fi
	if ! cat "$h" >> "$TMP/headers"; then
		echo "gen_facade: cannot read $h" >&2
		exit 1
	fi
done
SRC=$SRC TMP=$TMP HDRS=$TMP/headers "$AWK" "$prog" </dev/null

{
	cat <<'EOF'
#
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Generated by tools/facade/gen_facade.sh from the facade headers
# (include/drm); do not edit. misc/drm_core is linked with -B reduce and
# this mapfile: the module entry points and the facade stay global,
# every other symbol (the Rust core, compiler builtins) becomes local,
# so no driver can resolve against it.
#
$mapfile_version 2

SYMBOL_SCOPE {
	global:
		_init;
		_fini;
		_info;
EOF
	cat "$TMP/core"
	cat <<'EOF'
	local:
		*;
};
EOF
} > "$CORE_MAP"

{
	cat <<'EOF'
#
# SPDX-License-Identifier: MIT
# Copyright 2026 The illumos-drm authors
#
# Generated by tools/facade/gen_facade.sh from the facade headers;
# do not edit. The symbols of misc/drm_core a driver may use: link with
#   ld -ztype=kmod -N misc/drm_core -z defs -M ddi.mapfile -M drm_facade.mapfile
#
$mapfile_version 2

SYMBOL_SCOPE {
	global:
EOF
	cat "$TMP/facade"
	echo "};"
} > "$FACADE_MAP"

{
	cat <<'EOF'
/*
 * SPDX-License-Identifier: MIT
 * Copyright 2026 The illumos-drm authors
 *
 * Generated by tools/facade/gen_facade.sh; do not edit.
 *
 * The C half of the facade layout check: the size of every facade
 * structure and the offset of every named field as gcc lays them out for
 * the illumos kernel. Nothing runs: the values are emitted into the
 * assembly (the asm-offsets technique), so the kernel headers can be used
 * as a kernel compile uses them. On illumos:
 *
 *	gcc -m64 -D_KERNEL -std=gnu99 -I<illumos-drm>/include -S -o - \
 *	    facade_layout.c | sed -n 's/^.*@@ //p' | tr -d '"' > out
 *	cargo xtask facade-check out
 */

#include <drm/drm_facade.h>

#define	SZ(n, t)	__asm__ volatile("\n.ascii \"@@ size " n " %c0\"" \
	: : "i" (sizeof (t)))
#define	OFF(n, t, f)	__asm__ volatile("\n.ascii \"@@ offset " n "." #f \
	" %c0\"" : : "i" (offsetof(t, f)))

void facade_layout(void);

void
facade_layout(void)
{
EOF
	cat "$TMP/c"
	echo "}"
} > "$LAYOUT"

{
	cat <<'EOF'
// Generated by tools/facade/gen_facade.sh; do not edit.

//! The Rust half of the facade layout check: the same lines as
//! `tools/facade/facade_layout.c`, from drm-facade-sys.

use core::mem::{offset_of, size_of};

use drm_facade_sys as f;

/// Every structure size and named field offset, one line each.
pub fn lines() -> Vec<String> {
    vec![
EOF
	cat "$TMP/r"
	cat <<'EOF'
    ]
}
EOF
} > "$TABLE"

cat "$TMP/summary"
