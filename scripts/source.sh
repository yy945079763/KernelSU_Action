#!/usr/bin/env bash
# Fetch the kernel source tree.

set -euo pipefail
# shellcheck source=scripts/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

WORKSPACE=${WORKSPACE:?WORKSPACE must be set}
KERNEL_DIR="${WORKSPACE}/android-kernel"

group "Cloning kernel source"
info "${KERNEL_SOURCE} @ ${KERNEL_SOURCE_BRANCH}"

ref_exists "$KERNEL_SOURCE" "$KERNEL_SOURCE_BRANCH" \
	|| die "branch/tag '${KERNEL_SOURCE_BRANCH}' does not exist in ${KERNEL_SOURCE}"

git_clone_ref "$KERNEL_SOURCE" "$KERNEL_SOURCE_BRANCH" "$KERNEL_DIR" true

# OnePlus ships the closed-source half of the tree (vendor/oplus, vendor/qcom
# and techpack) as a separate repository. The kernel tree links to it with
# relative symlinks such as
#   kernel/sched_assist -> ../../../vendor/oplus/kernel/oplus_performance/sched_assist/
# which resolve to <two levels above KERNEL_DIR>/vendor. Stage it there, or the
# symlinks stay dangling and the build dies on the first missing header.
if [ -n "${KERNEL_MODULES_SOURCE:-}" ]; then
	group "Staging OnePlus vendor tree"
	MODULES_DIR="${WORKSPACE}/modules-src"
	MODULES_BRANCH=${KERNEL_MODULES_BRANCH:-${KERNEL_SOURCE_BRANCH}}
	info "${KERNEL_MODULES_SOURCE} @ ${MODULES_BRANCH}"
	ref_exists "$KERNEL_MODULES_SOURCE" "$MODULES_BRANCH" \
		|| die "branch/tag '${MODULES_BRANCH}' does not exist in ${KERNEL_MODULES_SOURCE}"
	rm -rf "$MODULES_DIR"
	git clone --depth 1 --filter=blob:none --sparse \
		--branch "$MODULES_BRANCH" "$KERNEL_MODULES_SOURCE" "$MODULES_DIR"
	git -C "$MODULES_DIR" sparse-checkout set \
		vendor/oplus vendor/qcom/proprietary/devicetree-4.19 kernel

	VENDOR_ROOT="$(cd "${KERNEL_DIR}/../.." && pwd)"
	mkdir -p "${VENDOR_ROOT}/vendor"
	if [ -d "${MODULES_DIR}/vendor/oplus" ]; then
		cp -a "${MODULES_DIR}/vendor/oplus" "${VENDOR_ROOT}/vendor/"
	fi
	if [ -d "${MODULES_DIR}/vendor/qcom/proprietary/devicetree-4.19" ]; then
		mkdir -p "${VENDOR_ROOT}/vendor/qcom/proprietary"
		cp -a "${MODULES_DIR}/vendor/qcom/proprietary/devicetree-4.19" \
			"${VENDOR_ROOT}/vendor/qcom/proprietary/"
	fi

	for tp in camera display video; do
		if [ -d "${MODULES_DIR}/kernel/msm-4.19/techpack/${tp}" ]; then
			mkdir -p "${KERNEL_DIR}/techpack/${tp}"
			cp -a "${MODULES_DIR}/kernel/msm-4.19/techpack/${tp}/." \
				"${KERNEL_DIR}/techpack/${tp}/"
		fi
	done

	# --- vendor include shims -------------------------------------------------
	# OnePlus' released charger code carries includes written for their internal
	# layout, e.g.
	#   #include "../../../../kernel/msm-4.19/drivers/power/supply/qcom/storm-watch.h"
	# From vendor/oplus/kernel/charger/v1/charger_ic four levels up lands on
	# <tree>/vendor, and from the symlinked drivers/power/oplus/v1/charger_ic it
	# lands on <tree>/drivers; either way the preprocessor then looks for a
	# kernel/msm-4.19 subtree that the public release does not ship. Point both
	# spellings back at the kernel tree we are building, so the headers resolve.
	# Absolute targets: the relative depth differs for each of the three spellings
	# and getting it wrong leaves a dangling link, so point straight at KERNEL_DIR.
	mkdir -p "${KERNEL_DIR}/drivers/kernel"
	ln -sfn "${KERNEL_DIR}" "${KERNEL_DIR}/drivers/kernel/msm-4.19"
	# Four levels up from charger_ic lands on <tree>/vendor when the include is
	# spelled through the real path ...
	mkdir -p "${VENDOR_ROOT}/vendor/kernel"
	ln -sfn "${KERNEL_DIR}" "${VENDOR_ROOT}/vendor/kernel/msm-4.19"
	# ... and on <tree>/vendor/oplus when the preprocessor works from the
	# symlinked drivers/power/oplus spelling.
	mkdir -p "${VENDOR_ROOT}/vendor/oplus/kernel"
	ln -sfn "${KERNEL_DIR}" "${VENDOR_ROOT}/vendor/oplus/kernel/msm-4.19"

	# --- vendor source fixes needed by clang's integrated assembler ----------
	# fs/erofs points at vendor/oplus/kernel_4.19/erofs.  Its lz4armv8.S is
	# written for GNU as (the LOCAL macro plus two instantiations of one macro
	# with global labels), which clang rejects with "unrecognized instruction
	# mnemonic" / "symbol already defined".  Drop the asm accelerator and let
	# the portable C LZ4 decoder in lz4.c do the work.
	python3 - "${VENDOR_ROOT}" <<'PY'
import os
import re
import sys

root = sys.argv[1]
pattern = re.compile(
    r'^erofs-\$\(CONFIG_ARM64\) \+= \$\(addprefix lz4armv8/'
    r'.*?^[ \t]*\)[ \t]*\n',
    re.S | re.M,
)
old_if = '#if defined(CONFIG_ARM64) && defined(CONFIG_KERNEL_MODE_NEON)'
new_if = '#if 0 /* lz4armv8.S is not clang-IAS compatible; use the C LZ4 decoder */'

fixed = 0
for dirpath, _dirnames, filenames in os.walk(os.path.join(root, 'vendor')):
    if os.path.basename(dirpath) != 'erofs' or 'Makefile' not in filenames:
        continue
    hdr = os.path.join(dirpath, 'lz4armv8', 'lz4accel.h')
    if not os.path.isfile(hdr):
        continue
    mk = os.path.join(dirpath, 'Makefile')
    text = open(mk, encoding='utf-8').read()
    text2 = pattern.sub('', text)
    if text2 != text:
        open(mk, 'w', encoding='utf-8').write(text2)
    head = open(hdr, encoding='utf-8').read()
    head2 = head.replace(old_if, new_if)
    if head2 != head:
        open(hdr, 'w', encoding='utf-8').write(head2)
    if text2 != text or head2 != head:
        fixed += 1
        print('erofs: disabled lz4armv8 asm accelerator in %s' % dirpath)
print('erofs vendor fixes applied: %d' % fixed)
PY
	ok "vendor source fixes applied"

	rm -rf "$MODULES_DIR"
	ok "vendor tree staged at ${VENDOR_ROOT}/vendor"
	endgroup
fi

KVER=$(kernel_version "$KERNEL_DIR") \
	|| die "could not read VERSION/PATCHLEVEL from ${KERNEL_DIR}/Makefile -- is this a kernel tree?"
COMMIT_SHA=$(git -C "$KERNEL_DIR" rev-parse --short HEAD 2>/dev/null || echo "unknown")

export_env KERNEL_VERSION "$KVER"
export_env KERNEL_DIR "$KERNEL_DIR"
export_env KERNEL_COMMIT_SHA "$COMMIT_SHA"
ok "kernel source ready (Linux ${KVER}, commit ${COMMIT_SHA})"
summary "| Kernel | \`${KERNEL_SOURCE##*/}\` @ \`${KERNEL_SOURCE_BRANCH}\` (\`${COMMIT_SHA}\`, Linux ${KVER}) |"

# LOCALVERSION is used purely to decorate artifact names.
if is_true "${ADD_LOCALVERSION_TO_FILENAME:-false}" && [ -f "${KERNEL_DIR}/localversion" ]; then
	export_env LOCALVERSION "$(cat "${KERNEL_DIR}/localversion")"
else
	export_env LOCALVERSION ""
fi
endgroup
