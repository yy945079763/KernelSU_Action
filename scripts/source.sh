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
