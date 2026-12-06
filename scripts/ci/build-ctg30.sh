#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
set -Eeuo pipefail

source_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
cd "$source_dir"

BOARD=${BOARD:-ctg30-v10}
BUILD_MODULES=${BUILD_MODULES:-true}
case "$BOARD" in
    ctg30-v10|ctg30-v11) ;;
    *) echo "Unsupported CTG30 board revision: $BOARD" >&2; exit 2 ;;
esac
case "$BUILD_MODULES" in
    true|false) ;;
    *) echo 'BUILD_MODULES must be true or false.' >&2; exit 2 ;;
esac
JOBS=${JOBS:-$(nproc)}
if [[ ! "$JOBS" =~ ^[1-9][0-9]*$ ]]; then
    echo 'JOBS must be a positive integer.' >&2
    exit 2
fi

readonly defconfig=rockchip_defconfig
readonly dtb=rk3588s-tablet-ctg30-ssd-${BOARD##*-}.dtb
readonly build_dir="$source_dir/out/ctg30-${BOARD#ctg30-}"
readonly artifact_dir="$source_dir/out/ci-artifacts/ctg30"
readonly log_dir="$source_dir/out/ci-logs/ctg30"
mkdir -p "$build_dir" "$artifact_dir" "$log_dir"
exec > >(tee "$log_dir/build.log") 2>&1

if [[ -n ${TOOLCHAIN_DIR:-} ]]; then
    export PATH="$TOOLCHAIN_DIR/bin:$PATH"
fi
for tool in clang ld.lld llvm-ar llvm-nm llvm-objcopy llvm-strip \
            make gcc flex bison bc lz4 python3 depmod tar xz sha256sum; do
    command -v "$tool" >/dev/null || { echo "Missing build dependency: $tool" >&2; exit 1; }
done
if ! clang --version | head -n 1 | grep -q 'clang version 12\.'; then
    echo 'Expected AOSP clang-r416183b (Clang 12). Run setup-clang.sh first.' >&2
    exit 1
fi
for input in "arch/arm64/configs/$defconfig" "arch/arm64/boot/dts/rockchip/${dtb%.dtb}.dts"; do
    [[ -s "$input" ]] || { echo "Missing kernel input: $input" >&2; exit 1; }
done

commit=${GITHUB_SHA:-$(git rev-parse HEAD 2>/dev/null || printf 'local')}
export KBUILD_BUILD_USER=${KBUILD_BUILD_USER:-github-actions}
export KBUILD_BUILD_HOST=${KBUILD_BUILD_HOST:-ctg30-builder}
export KBUILD_BUILD_VERSION=${KBUILD_BUILD_VERSION:-1}
export KBUILD_BUILD_TIMESTAMP=${KBUILD_BUILD_TIMESTAMP:-$(git show -s --format=%cD HEAD 2>/dev/null || date -u)}

# The stock kernel reports "5.10.66-abeng..20250712.160810" although its
# CONFIG_LOCALVERSION is empty; the suffix comes from the LOCALVERSION env var.
# Stock vendor modules carry that exact vermagic, so the release string must match
# or every module refuses to load ("version magic ... should be ...").
STOCK_LOCALVERSION=${STOCK_LOCALVERSION--abeng..20250712.160810}
make_args=(-C "$source_dir" "O=$build_dir" ARCH=arm64 LLVM=1 LLVM_IAS=1
           CROSS_COMPILE=aarch64-linux-gnu- CROSS_COMPILE_COMPAT=arm-linux-gnueabi-
           "LOCALVERSION=$STOCK_LOCALVERSION")
if [[ ${USE_CCACHE:-false} == true ]]; then
    command -v ccache >/dev/null || { echo 'USE_CCACHE=true but ccache is missing.' >&2; exit 1; }
    export CCACHE_BASEDIR=${CCACHE_BASEDIR:-$source_dir}
    export CCACHE_COMPILERCHECK=content
    make_args+=("CC=ccache clang")
    ccache --zero-stats
fi

printf 'Board: %s\nDefconfig: %s\nDTB: %s\nCommit: %s\nJobs: %s\n' \
    "$BOARD" "$defconfig" "$dtb" "$commit" "$JOBS"
clang --version
ld.lld --version
make "${make_args[@]}" "$defconfig"
make "${make_args[@]}" olddefconfig
# Options enabled in the stock kernel's /proc/config.gz but not by rockchip_defconfig.
# GKI_HIDDEN_GPU_CONFIGS selects MMU_NOTIFIER/HMM_MIRROR/TRACE_GPU_MEM, which change
# struct layouts (and symbol CRCs) that the stock GPU module depends on.
"$source_dir/scripts/config" --file "$build_dir/.config" \
    -e GKI_HIDDEN_GPU_CONFIGS -e KSM -e ZRAM_WRITEBACK -e RK805_PWRKEY_NO_PANIC \
    -m IKHEADERS
make "${make_args[@]}" olddefconfig
for opt in GKI_HIDDEN_GPU_CONFIGS MMU_NOTIFIER HMM_MIRROR; do
    grep -q "^CONFIG_$opt=y" "$build_dir/.config" || { echo "CONFIG_$opt is not enabled." >&2; exit 1; }
done
cp "$build_dir/.config" "$log_dir/kernel.config"

# The BSP's %.img rule does NOT build modules for out-of-tree O= builds.
# Build them explicitly instead of relying on that rule.
targets=(Image Image.lz4 "rockchip/$dtb")
if [[ "$BUILD_MODULES" == true ]]; then targets+=(modules); fi
make "${make_args[@]}" -j"$JOBS" "${targets[@]}"
kernel_release_built=$(cat "$build_dir/include/config/kernel.release")
echo "Kernel release: $kernel_release_built"
if [[ -n "$STOCK_LOCALVERSION" && "$kernel_release_built" != *"$STOCK_LOCALVERSION" ]]; then
    echo "Kernel release does not end with $STOCK_LOCALVERSION" >&2
    exit 1
fi

# Keep the vendor resource/boot layout. The script must run from the object
# directory because scripts/resource_tool is a generated host executable there.
# BOOT_IMG/BOOT_ITS stay unset; the stock Android ramdisk (repo root "ramdisk",
# gzip cpio) is injected as ramdisk.img, which scripts/mkimg picks up from
# $objtree. Without it the kernel finds no /init and cannot boot Android.
if [[ -s "$source_dir/ramdisk" ]]; then
    gzip -t "$source_dir/ramdisk" || { echo 'ramdisk is not valid gzip.' >&2; exit 1; }
    cp "$source_dir/ramdisk" "$build_dir/ramdisk.img"
else
    rm -f "$build_dir/ramdisk.img"
    echo 'WARNING: no ramdisk in repo root; boot.img will NOT be bootable.' >&2
fi
(
    cd "$build_dir"
    unset BOOT_IMG BOOT_ITS
    ARCH=arm64 srctree="$source_dir" objtree="$build_dir" \
        bash "$source_dir/scripts/mkimg" --dtb "$dtb"
)

stage=$(mktemp -d "$build_dir/ci-package.XXXXXX")
module_stage=''
cleanup() {
    status=$?
    rm -rf -- "$stage"
    if [[ -n "$module_stage" ]]; then rm -rf -- "$module_stage"; fi
    if [[ ${USE_CCACHE:-false} == true ]]; then ccache --show-stats || true; fi
    exit "$status"
}
trap cleanup EXIT

for image in boot.img zboot.img resource.img arch/arm64/boot/Image arch/arm64/boot/Image.lz4; do
    [[ -s "$build_dir/$image" ]] || { echo "Expected image was not generated: $image" >&2; exit 1; }
    cp "$build_dir/$image" "$stage/"
done
cp "$build_dir/arch/arm64/boot/dts/rockchip/$dtb" "$stage/"
cp "$build_dir/.config" "$stage/kernel.config"
cp "$build_dir/System.map" "$stage/"
cp "$source_dir/arch/arm64/configs/$defconfig" "$stage/$defconfig"

for metadata in Module.symvers modules.order modules.builtin modules.builtin.modinfo; do
    if [[ -f "$build_dir/$metadata" ]]; then cp "$build_dir/$metadata" "$stage/"; fi
done

if [[ "$BUILD_MODULES" == true ]]; then
    module_stage=$(mktemp -d "$build_dir/ci-modules.XXXXXX")
    # Installation must not resolve dependencies against the runner's /lib/modules.
    # depmod runs separately against the staged kernel release and System.map.
    make "${make_args[@]}" "INSTALL_MOD_PATH=$module_stage" INSTALL_MOD_STRIP=1 \
        DEPMOD=true modules_install
    kernel_release=$(cat "$build_dir/include/config/kernel.release")
    modules_path="$module_stage/lib/modules/$kernel_release"
    rm -f "$modules_path/build" "$modules_path/source"
    depmod -b "$module_stage" -F "$build_dir/System.map" "$kernel_release"
    tar -C "$module_stage" -cJf "$stage/modules.tar.xz" lib
fi

{
    printf 'board=%s\ndefconfig=%s\ndtb=%s\ncommit=%s\nbuild_modules=%s\n' \
        "$BOARD" "$defconfig" "$dtb" "$commit" "$BUILD_MODULES"
    printf 'kernel_release=%s\n' "$(cat "$build_dir/include/config/kernel.release")"
    printf 'build_timestamp=%s\n' "$KBUILD_BUILD_TIMESTAMP"
    printf 'clang='; clang --version | head -n 1
    printf 'linker='; ld.lld --version | head -n 1
    if [[ -n ${TOOLCHAIN_DIR:-} && -f "$TOOLCHAIN_DIR/.ci-toolchain-commit" ]]; then
        printf 'aosp_toolchain_commit=%s\n' "$(cat "$TOOLCHAIN_DIR/.ci-toolchain-commit")"
    fi
} > "$stage/build-info.txt"

cat > "$stage/READ-ME-FIRST.txt" <<'NOTICE'
CTG30 Android 12 / Linux 5.10 build artifacts

IMPORTANT: THIS IS NOT A VERIFIED FLASHABLE FIRMWARE PACKAGE.
- Match V10/V11 to the actual device-tree compatible string on the device.
- boot.img and zboot.img use the vendor's reference mkimg format.
- They contain the stock ramdisk from the repo root (if present) but NO AVB signature.
- No boot partition size, boot-header version, rollback index, vendor module
  compatibility, verified-boot state or real-device boot has been verified.
- Use Image/Image.lz4 and the matching DTB/resource.img to repack an ORIGINAL
  boot image using the device's original layout and signing requirements.
- Keep a known-good original boot image and a tested recovery method.
- Building this kernel does not unlock the bootloader or make flashing safe.
- modules.tar.xz, when present, contains modules for this exact build only.
NOTICE

(
    cd "$stage"
    # SHA256SUMS is deliberately excluded from its own input set.
    # shellcheck disable=SC2094
    find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS
)
package="ctg30-${BOARD#ctg30-}-${commit:0:12}.tar.xz"
tar -C "$stage" -cJf "$artifact_dir/$package" .
(
    cd "$artifact_dir"
    sha256sum "$package" > "$package.sha256"
)
printf 'Build completed: %s/%s\n' "$artifact_dir" "$package"
