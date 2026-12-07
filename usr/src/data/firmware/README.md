# Intel DMC firmware

Unmodified binaries from linux-firmware commit
6569484e6b57bc1c688b383ba6719bf2e25574c4:
https://kernel.googlesource.com/pub/scm/linux/kernel/git/firmware/linux-firmware/+/6569484e6b57bc1c688b383ba6719bf2e25574c4/

The upstream WHENCE identifies these i915 DMC files under LICENSE.i915.
The complete license is included unchanged and shipped in the IPS license action.
These are binary firmware, not MIT source; do not include them in source licence
whitelists or modify them. No GuC/HuC blobs are supplied.

SHA256:
- i915/skl_dmc_ver1_27.bin: d3b6dc1a39bb2aeb37a1179f2b4e8145c24986da78c533571a5712dc91ec3f61
- i915/kbl_dmc_ver1_04.bin: 2cde41c3e5ad181423bcc3e98ff9c49f743c88f18646af4d0b3c3a9664b831a1
- LICENSE.i915: 8542aeabf2761935122d693561e16766ce1bcc2b0d003204f9040b7d6d929f2e

SKL requests the first file; KBL/CFL/WHL/CML request the second. The driver
retains its INIT power reference if firmware cannot be loaded. Kernel runtime
PM remains constrained by the illumos shim; firmware presence is not evidence
of suspend or runtime power-saving support.

# AMD GPU firmware (amdgpu, Tahiti and Polaris 11)

Unmodified binaries from linux-firmware commit
16a7a3f83c2f83239b0395faac8da4acbbbb0ffe (2026-11-24), under their own
names in `amdgpu/`:
https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/tree/amdgpu?id=16a7a3f83c2f83239b0395faac8da4acbbbb0ffe

That commit's WHENCE lists all 29 files in its section
`Driver: amdgpu - AMD Radeon`, whose licence line is
`Licence: Redistributable. See LICENSE.amdgpu for details.`, followed by
`SPDX-License-Identifier: LicenseRef-LICENSE.amdgpu`; the licence is
`LICENSES/LICENSE.amdgpu` at that commit. `LICENSE.amdgpu` here is that
file unchanged and is shipped in the IPS license action of
`driver/graphics/amdgpu-firmware`. It permits redistribution in binary
form only, requires the notices to accompany the files, and forbids
reverse engineering, decompilation and disassembly. These are binary
firmware, not MIT source. This project keeps them byte-identical to the
verified files recorded in SOURCES; do not modify them (a rule of this
project, not a quotation of the licence).

The pin and the SHA-256 of every file and of the licence are recorded in
one place, `amdgpu/SOURCES`; `amdgpu/LICENCE-RECORD.md` quotes the WHENCE
lines and the licence terms. The firmware is never committed (`.gitignore`).
Fetch it, checked against SOURCES, with

    sh usr/src/tools/build/fetch-amdgpu-firmware.sh

(`LINUX_FIRMWARE_URL` overrides the base URL; files already present with
the right hash are not fetched again). `dmake install` (`stage.sh`) then:

- stages none and skips the package when nothing exists at any of the
  firmware paths;
- stages all of them when all are regular files and match SOURCES;
- fails, naming the file, when some are missing, one is not a regular
  file (a directory or a link to nothing), or a hash differs.

In every case it first checks the committed `LICENSE.amdgpu` against the
`licence` line of SOURCES and fails, naming the file, when it differs or
that line is missing.

`dmake package` publishes `driver/graphics/amdgpu-firmware` exactly when
`dmake install` staged the firmware, and says so when it skips it. Before
it creates or changes the repository it checks the staged licence and
firmware in the proto area against the current SOURCES
(`usr/src/tools/build/check-amdgpu-firmware.sh`, which `stage.sh` uses
on the workspace) and fails, naming the file, on a mismatch. The package
keeps its own version, `20261124,5.11-2026.0.0.0`: `PKG_SERIAL`
re-versions the driver set, not the firmware.
`driver/graphics/amdgpu` requires `driver/graphics/amdgpu-firmware`, so a
repository built without the firmware files holds a driver package that
cannot be installed until a repository with `amdgpu-firmware` is also
configured.

amdgpu requests these for Tahiti: gfx_v6_0 (pfp, me, ce, rlc), gmc_v6_0
(mc), si_dpm (smc; Tahiti has no _k_smc variant), UVD 3.1 (uvd), VCE 1.0
(vce_1_0_0.bin, the one VCE 1 image amdgpu requests for Tahiti, Pitcairn
and Verde).

For Polaris 11 (Display Core, DCE 11.2) it requests gfx_v8_0 (ce, me,
pfp, mec, mec2, each also as the _2 image it tries first, and rlc),
gmc_v8_0 (mc, or k_mc on the boards that need it), smu7 (smc, smc_sk,
k_smc or k2_smc, by board), sdma_v3_0 (sdma, sdma1), UVD 6.3 (uvd) and
VCE 3.4 (vce): the 21 polaris11_ files.

Earlier this section gave a Debian firmware-amd-graphics package (and
linux-firmware master for vce_1_0_0.bin) as the source, and LICENSE.amdgpu
held Debian's rendering of the licence. The eight files at the commit
above are byte-identical to the ones listed then (same SHA-256), so they
are now taken from it. LICENSE.amdgpu is now the upstream text: its body
is identical to the earlier copy, and AMD's copyright line replaces that
copy's introductory note.
