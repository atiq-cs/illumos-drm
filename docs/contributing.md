# Contributing

## Tests, build steps and checks

Tests, build steps and CI checks are POSIX shell (with POSIX awk; on
illumos `nawk`) or Rust. A new Python file is not to be invoked from a
makefile, a check script or the workflow.

`usr/src/tools/build/check-no-python.sh` enforces this. The hosted CI job
runs it on every change, and `dmake check` runs it when the tree has a
`.git` at its top (it lists the tracked files with git, and fails if git
cannot be used; a build from a source archive skips it). Among the
tracked files it scans the makefiles and make fragments (`Makefile*`,
`makefile*`, `GNUmakefile*`, `Targetdirs`, `*.mk`, `*.mak`, `*.inc`,
`*.am`), the shell scripts (`*.sh`, `*.ksh`, `*.bash` and any file
starting with `#!`), everything under `.forgejo/`, and every file without
a suffix except documentation (`README*`, `LICENSE*`, `COPYING*`,
`SOURCES`, `PIN`); symbolic links are read through, except links to
directories. The match is lexical: a line that is not a comment fails
when it names a Python interpreter or a `.py` file, also in a message or
other plain text, or when it contains the basename of an allowed
regeneration script (`generate.sh`) as a whole file name, whatever
directory comes before it: not next to a letter, digit, `_`, `.`, `-` or
`+`, except that a `+`, `-` or `@` starting a word (a make command
prefix) does not count as part of the name. It also fails on a tracked Python file that
is not listed in `usr/src/tools/build/python-generators.txt`. That file
is the one list of the generators below, of the scripts allowed to run
them, and of the scanned files allowed to contain such a basename
because they mean a different script of that name (`names` lines, each
with its reason); a new generator has to be added there, and to this
note.

The guard catches accidents and plain additions, not a deliberate
evasion. It does not see a helper that is run or sourced under a name in
none of these classes (`helper.txt`, say), nor an interpreter whose name
is assembled at run time or passed in from the environment (`$PYTHON`).
Nor does it tell which script a file with a `names` line means: the line
allows the basename everywhere in that file, so such a file could run the
listed regeneration script unnoticed. A new `names` line is to be
reviewed like a new generator.

## Python, developer-run only, not executed by build, check or CI

These generators write files that are committed. A maintainer reruns
them when the input changes and commits the result; nothing in the
build, `dmake check`, `lint`, `package` or CI runs them.

- `usr/src/tools/uapi/gen_uapi.py`: the `DRM_IOCTL_*` numbers
  (`usr/src/uts/common/io/drm/drm-uapi/src/ioctl.rs`) and both halves of the uAPI layout check
  (`usr/src/tools/uapi/drm_layout.c`, `usr/src/tools/xtask/src/uapi_table.rs`).
  Run by `ILLUMOS_GATE=<illumos-gate checkout> usr/src/tools/uapi/generate.sh`,
  after bindgen.
- `usr/src/tools/uapi/gen_abi.py`: `usr/src/uts/common/io/drm/drm-uapi/src/abi.rs`, compile-time
  assertions with gcc's layouts on illumos. Run by hand after the gcc
  output is regenerated:
  `python3 usr/src/tools/uapi/gen_abi.py <the committed usr/src/tools/uapi/drm_layout.*.out> .`
- `usr/src/uts/common/io/drm/drm-core/tests/edid/gen_edid.py`: the
  synthetic EDID test blobs (`rdrmnull.bin`, `hdmi-1080p.bin`,
  `dvi-1600x1200-edid13.bin`) in its own directory. Run by hand, without
  arguments: `python3 usr/src/uts/common/io/drm/drm-core/tests/edid/gen_edid.py`
- `usr/src/uts/intel/io/i915n/config/gen-config.py`: `usr/src/uts/intel/io/i915n/config.h`, the
  `CONFIG_*` values of i915 and `misc/drm_kms`. Run by hand on the full
  pinned Linux checkout when the pin moves:
  `python3 usr/src/uts/intel/io/i915n/config/gen-config.py <linux> > usr/src/uts/intel/io/i915n/config.h`
- `usr/src/uts/intel/io/i915n/illumos/gen-nodisplay.py`: the headless
  build's display stubs `illumos/i915_nodisplay.c` for the display symbols
  the headless objects import (the committed `illumos/display-symbols.txt`
  lists the 108 names the current stubs cover) and, with `--excluded`,
  the display build's `illumos/i915_excluded.c`. Run by hand on the full pinned Linux checkout:
  `python3 usr/src/uts/intel/io/i915n/illumos/gen-nodisplay.py <linux> usr/src/uts/intel/io/i915n/illumos/display-symbols.txt > usr/src/uts/intel/io/i915n/illumos/i915_nodisplay.c`
  and
  `python3 usr/src/uts/intel/io/i915n/illumos/gen-nodisplay.py --excluded <linux> > usr/src/uts/intel/io/i915n/illumos/i915_excluded.c`.
- `usr/src/uts/intel/io/i915n/illumos/gen-trace-stubs.py`: the four MIT
  stand-in tracepoint headers under `usr/src/contrib/linux`
  (`drivers/gpu/drm/i915/i915_trace.h`,
  `drivers/gpu/drm/i915/intel_uncore_trace.h`,
  `drivers/gpu/drm/i915/display/intel_display_trace.h`,
  `drivers/gpu/drm/drm_trace.h`). Run by hand on each original header of the pinned
  upstream checkout: `python3 usr/src/uts/intel/io/i915n/illumos/gen-trace-stubs.py <original header> <output>`
  (see `usr/src/contrib/linux/README`).

`usr/src/tools/facade/gen_facade.sh`, which derives the facade mapfiles
and layout tables from `drm-facade-sys`'s bindings, is shell: CI reruns
it in `usr/src/tools/facade/check-generated.sh`.
