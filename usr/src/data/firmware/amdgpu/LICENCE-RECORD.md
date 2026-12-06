# Licence record: amdgpu firmware (Tahiti)

A record of sources and quotations, not legal advice.

## Pin

linux-firmware commit `16a7a3f83c2f83239b0395faac8da4acbbbb0ffe`
(2026-11-24), https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git

## Files

Each file is fetched from its own path at the pin; the SHA-256 of each is in
`SOURCES` (this directory), which is the only copy of the hashes.

| Delivered as `kernel/firmware/` | Path at the pin | Bytes |
| --- | --- | ---: |
| `amdgpu/tahiti_ce.bin` | `amdgpu/tahiti_ce.bin` | 8832 |
| `amdgpu/tahiti_mc.bin` | `amdgpu/tahiti_mc.bin` | 31776 |
| `amdgpu/tahiti_me.bin` | `amdgpu/tahiti_me.bin` | 8832 |
| `amdgpu/tahiti_pfp.bin` | `amdgpu/tahiti_pfp.bin` | 8832 |
| `amdgpu/tahiti_rlc.bin` | `amdgpu/tahiti_rlc.bin` | 8448 |
| `amdgpu/tahiti_smc.bin` | `amdgpu/tahiti_smc.bin` | 63932 |
| `amdgpu/tahiti_uvd.bin` | `amdgpu/tahiti_uvd.bin` | 219928 |
| `amdgpu/vce_1_0_0.bin` | `amdgpu/vce_1_0_0.bin` | 48680 |

## WHENCE

Lines of `WHENCE` at the pin, with their line numbers; other lines omitted:

```text
2267: Driver: amdgpu - AMD Radeon
2269: File: amdgpu/tahiti_ce.bin
2271: File: amdgpu/tahiti_mc.bin
2272: File: amdgpu/tahiti_me.bin
2273: File: amdgpu/tahiti_pfp.bin
2274: File: amdgpu/tahiti_rlc.bin
2275: File: amdgpu/tahiti_smc.bin
2276: File: amdgpu/tahiti_uvd.bin
2991: File: amdgpu/vce_1_0_0.bin
3012: Licence: Redistributable. See LICENSE.amdgpu for details.
3013: SPDX-License-Identifier: LicenseRef-LICENSE.amdgpu
```

## Licence

`LICENSES/LICENSE.amdgpu` at the pin, 2938 bytes; its SHA-256 is the
`licence` line of `SOURCES`. `../LICENSE.amdgpu` is that file unchanged and
is the payload of the IPS license action of `driver/graphics/amdgpu-firmware`.

Quoted with its line numbers:

```text
1: Copyright (C) 2024  Advanced Micro Devices, Inc. All rights reserved.
3: REDISTRIBUTION: Permission is hereby granted, free of any license fees,
4: to any person obtaining a copy of this microcode (the "Software"), to
5: install, reproduce, copy and distribute copies, in binary form only, of
6: the Software and to permit persons to whom the Software is provided to
7: do the same, provided that the following conditions are met:
9: No reverse engineering, decompilation, or disassembly of this Software
10: is permitted.
12: Redistributions must reproduce the above copyright notice, this
13: permission notice, and the following disclaimers and notices in the
14: Software documentation and/or other materials provided with the
15: Software.
```

Lines 17 to 43 are the warranty and liability disclaimers and lines 45 to 51
the export notice; the complete text is `../LICENSE.amdgpu`.
