# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 The illumos-drm authors
include $(CODEMGR_WS)/usr/src/Makefile.master
include $(SRC)/Targetdirs

all install clean clobber setup:
	@set -e; for m in $(MODULES); do \
	    (cd $(INTEL)/$$m && $(MAKE) -m parallel -j $(DMAKE_MAX_JOBS) $@); \
	    if test $$m = i915n; then t=$@; if test $$t = install; then t=all; fi; (cd $(INTEL)/i915n && $(MAKE) -m parallel -j $(DMAKE_MAX_JOBS) VARIANT=headless DISPLAY=0 $$t); fi; \
	done
	@cd $(SRC)/cmd/drmadm && $(MAKE) $@
	@cd $(SRC)/pkg && $(MAKE) $@

check:
	@sh $(BUILD_TOOLS)/check.sh

# One dry run from the top: it descends into usr/src, every module (i915n
# in both variants), cmd/drmadm and pkg, so the makefiles of all of them
# are read and every target of `all` is resolved.
lint:
	@cd $(CODEMGR_WS) && $(MAKE) -n all
	@pkglint $(SRC)/pkg/manifests/drm-core.p5m $(SRC)/pkg/manifests/drm-helpers.p5m $(SRC)/pkg/manifests/drm-kms.p5m $(SRC)/pkg/manifests/linuxkpi.p5m $(SRC)/pkg/manifests/i915n.p5m $(SRC)/pkg/manifests/amdgpu-firmware.p5m $(SRC)/pkg/manifests/amdgpu.p5m $(SRC)/pkg/manifests/virtio-gpu.p5m $(SRC)/pkg/manifests/drmadm.p5m

package:
	@cd $(SRC)/pkg && $(MAKE) package
