#!/usr/bin/env bash
# SPDX-License-Identifier: ISC
# fogos kernel build script (podman / Ubuntu 24.04).
#
# Usage:
#   build.sh doctor         Check host tools and step status (read-only)
#   build.sh fetch          Download all pinned inputs (sources, tools, OTA) and apply src/ patches
#   build.sh image          Import the official Ubuntu rootfs and build the compile image
#   build.sh bootstrap      doctor + fetch + image (first-time setup)
#   build.sh kernel         Compile the kernel in the container (--network=none)
#   build.sh boot           Extract stock boot from the pinned OTA, replace the kernel, and repack
#   build.sh sign           Re-sign and verify the full OTA with key/ (final artifact)
#   build.sh all            fetch + image + kernel + boot + sign
#
# Environment:
#   FOGOS_SRC_ROOT      Source directory (default: build/src)
#   FOGOS_BUILD_DIR     Build directory (default: build/)
#   FOGOS_BUILD_IMAGE   Local compile image (default: localhost/fogos-build:24.04.5)
#   FOGOS_BASE_IMAGE    Base image (default: localhost/ubuntu-base:24.04.5)
#   FOGOS_OTA_ZIP       Existing OTA zip to verify and reuse instead of downloading
#   FOGOS_KEY_DIR       Signing key directory (default: key/)
#   FOGOS_MIRROR_CONF   Mirror config file (default: mirrors.conf)
#   FOGOS_GITHUB_MIRROR / FOGOS_LINEAGEOS_MIRROR / FOGOS_CLANG_MIRROR / FOGOS_UBUNTU_BASE_MIRROR
#                       Override mirrors.conf (empty = official upstream)
#   FOGOS_*_URL / FOGOS_*_REPO  Override exact download URLs/repos
#   FOGOS_NET_RETRIES / FOGOS_NET_RETRY_DELAY  Network retries/seconds (default: 3/3)
#   JOBS                Parallel jobs (default: nproc)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REL="$(cd "$SCRIPT_DIR/.." && pwd)"
LOCK="$REL/src/versions.lock"
MIRRORS="${FOGOS_MIRROR_CONF:-$REL/mirrors.conf}"

die() { echo "build.sh: $*" >&2; exit 1; }
info() { echo "==> $*"; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing command: $1"; }

[[ -f "$LOCK" ]] || die "Missing $LOCK"
[[ -f "$MIRRORS" ]] || die "Missing mirror config: $MIRRORS"
# shellcheck source=../mirrors.conf
source "$MIRRORS"
# shellcheck source=../src/versions.lock
source "$LOCK"

BUILD="${FOGOS_BUILD_DIR:-$REL/build}"
CACHE="$BUILD/cache"
TOOLS="$BUILD/tools"
OUT="$BUILD/out"
KEY_DIR="${FOGOS_KEY_DIR:-$REL/key}"
SRC_ROOT="${FOGOS_SRC_ROOT:-$BUILD/src}"
[[ -n "$SRC_ROOT" && "$SRC_ROOT" != "/" ]] || die "Refusing to use / as source directory"

# Only clean up this script's own temporary staging directories; no partial source tree is left behind on failure or interruption.
cleanup_staging() {
    [[ -n "${SRC_ROOT:-}" && "$SRC_ROOT" != "/" ]] || return 0
    rm -rf -- "$SRC_ROOT/.kernel.tmp" "$SRC_ROOT/.KernelSU.tmp" "$SRC_ROOT/toolchain/.clang.tmp"
}
trap cleanup_staging EXIT

# Build directory and key directory must be completely separate; keys may only be managed manually.
BUILD_ABS="$(readlink -m "$BUILD")"
KEY_ABS="$(readlink -m "$KEY_DIR")"
[[ -n "$BUILD_ABS" && "$BUILD_ABS" != "/" ]] || die "Refusing to use / as build directory"
case "$BUILD_ABS/" in
    "$KEY_ABS/"*) die "Build directory is inside key directory: $BUILD_ABS" ;;
esac
case "$KEY_ABS/" in
    "$BUILD_ABS/"*) die "Build directory contains key directory $KEY_ABS: $BUILD_ABS" ;;
esac

IMAGE="${FOGOS_BUILD_IMAGE:-localhost/fogos-build:24.04.5}"
BASE_IMAGE="${FOGOS_BASE_IMAGE:-localhost/ubuntu-base:24.04.5}"
JOBS="${JOBS:-$(nproc)}"
NET_RETRIES="${FOGOS_NET_RETRIES:-3}"
NET_RETRY_DELAY="${FOGOS_NET_RETRY_DELAY:-3}"
[[ "$NET_RETRIES" =~ ^[1-9][0-9]*$ ]] || die "Invalid FOGOS_NET_RETRIES (must be >= 1): $NET_RETRIES"
[[ "$NET_RETRY_DELAY" =~ ^[0-9]+$ ]] || die "Invalid FOGOS_NET_RETRY_DELAY (must be >= 0): $NET_RETRY_DELAY"
export GIT_TERMINAL_PROMPT=0

github_mirror_url() {
    local upstream="$1"
    if [[ -n "${FOGOS_GITHUB_MIRROR:-}" ]]; then
        printf '%s%s' "${FOGOS_GITHUB_MIRROR%/}/" "$upstream"
    else
        printf '%s' "$upstream"
    fi
}

lineageos_ota_url() {
    local base="${FOGOS_LINEAGEOS_MIRROR:-$FOGOS_LINEAGEOS_UPSTREAM}"
    [[ -n "$base" ]] || die "LineageOS OTA base is empty (see $MIRRORS)"
    printf '%s/%s' "${base%/}" "${FOGOS_OTA_UPSTREAM_PATH#/}"
}

# Mirrors only affect download URLs; versions, commits, and SHA-256 checks are still pinned by versions.lock.
# When the corresponding line in mirrors.conf is commented out or left empty, the official URL from versions.lock is used automatically.
: "${FOGOS_OTA_URL:=$(lineageos_ota_url)}"
: "${FOGOS_KERNEL_ARCHIVE_URL:=$(github_mirror_url "$FOGOS_KERNEL_ARCHIVE_UPSTREAM")}"
: "${FOGOS_KERNELSU_REPO:=$(github_mirror_url "$FOGOS_KERNELSU_UPSTREAM")}"
: "${FOGOS_PAYLOAD_DUMPER_URL:=$(github_mirror_url "$FOGOS_PAYLOAD_DUMPER_UPSTREAM")}"
: "${FOGOS_MAGISK_APK_URL:=$(github_mirror_url "$FOGOS_MAGISK_APK_UPSTREAM")}"
: "${FOGOS_AVBROOT_URL:=$(github_mirror_url "$FOGOS_AVBROOT_UPSTREAM")}"
: "${FOGOS_CLANG_REPO:=${FOGOS_CLANG_MIRROR:-$FOGOS_CLANG_UPSTREAM}}"
if [[ -z "${FOGOS_UBUNTU_BASE_URL:-}" ]]; then
    if [[ -n "${FOGOS_UBUNTU_BASE_MIRROR:-}" ]]; then
        FOGOS_UBUNTU_BASE_URL="${FOGOS_UBUNTU_BASE_MIRROR%/}${FOGOS_UBUNTU_BASE_UPSTREAM_PATH}"
    else
        FOGOS_UBUNTU_BASE_URL="$FOGOS_UBUNTU_BASE_UPSTREAM"
    fi
fi

usage() {
    sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'
    exit "${1:-0}"
}

sha_ok() {
    local file="$1" sha="$2"
    [[ -f "$file" ]] && echo "$sha  $file" | sha256sum -c - >/dev/null 2>&1
}

retry_cmd() {
    local label="$1"
    shift
    local attempt=1
    until "$@"; do
        if (( attempt >= NET_RETRIES )); then
            return 1
        fi
        echo "==> $label failed (attempt $attempt/$NET_RETRIES); retrying in ${NET_RETRY_DELAY}s" >&2
        sleep "$NET_RETRY_DELAY"
        attempt=$((attempt + 1))
    done
}

git_clone_retry() {
    local dest="$1"
    shift
    local attempt=1
    while true; do
        rm -rf -- "$dest"
        if git clone --progress "$@" "$dest"; then
            return 0
        fi
        if (( attempt >= NET_RETRIES )); then
            return 1
        fi
        echo "==> git clone failed (attempt $attempt/$NET_RETRIES); retrying in ${NET_RETRY_DELAY}s" >&2
        sleep "$NET_RETRY_DELAY"
        attempt=$((attempt + 1))
    done
}

fetch_url() {
    local url="$1" dest="$2" sha="$3" label="$4"
    mkdir -p "$(dirname "$dest")"
    if [[ -f "$dest" ]]; then
        sha_ok "$dest" "$sha" || die "Cached file checksum mismatch; delete it and retry: $dest"
        return 0
    fi
    need_cmd curl
    info "Downloading $label"
    echo "    $url"
    if ! curl -fL --retry 3 --retry-delay 2 --retry-connrefused -o "$dest.part" "$url"; then
        rm -f "$dest.part"
        die "Download failed: $label ($url)"
    fi
    if ! sha_ok "$dest.part" "$sha"; then
        rm -f "$dest.part"
        die "SHA-256 mismatch: $label"
    fi
    mv "$dest.part" "$dest"
}

ensure_base_image() {
    if podman image exists "$BASE_IMAGE"; then
        return 0
    fi
    [[ "$BASE_IMAGE" == "localhost/ubuntu-base:24.04.5" ]] || \
        die "Base image $BASE_IMAGE does not exist; use the default localhost/ubuntu-base:24.04.5 or create it first"
    local tar="$CACHE/$FOGOS_UBUNTU_BASE_FILE"
    fetch_url "$FOGOS_UBUNTU_BASE_URL" "$tar" "$FOGOS_UBUNTU_BASE_SHA256" \
        "Ubuntu Base 24.04.5 rootfs"
    info "podman import $BASE_IMAGE"
    podman import "$tar" "$BASE_IMAGE"
}

kernel_markers_ok() {
    local kdir="$1"
    [[ -f "$kdir/fs/susfs.c" && -f "$kdir/include/linux/susfs.h" && -L "$kdir/drivers/kernelsu" && -f "$kdir/scripts/extract-cert.c" ]] || return 1
    grep -q 'SUSFS_VERSION' "$kdir/fs/susfs.c" || return 1
    grep -q 'OPENSSL_ENGINE_STUBS' "$kdir/scripts/extract-cert.c" || return 1
}

kernel_tree_ok() {
    local kdir="$1"
    kernel_markers_ok "$kdir" || return 1
    if [[ "$(cat "$kdir/.fogos-kernel-commit" 2>/dev/null || true)" == "$FOGOS_KERNEL_COMMIT" ]]; then
        return 0
    fi
    # Accept and migrate trees fetched by earlier release scripts (git-based).
    if [[ -d "$kdir/.git" ]] && command -v git >/dev/null 2>&1 &&
       git -C "$kdir" cat-file -e "${FOGOS_KERNEL_COMMIT}^{commit}" 2>/dev/null &&
       git -C "$kdir" merge-base --is-ancestor "$FOGOS_KERNEL_COMMIT" HEAD 2>/dev/null; then
        printf '%s\n' "$FOGOS_KERNEL_COMMIT" > "$kdir/.fogos-kernel-commit" || return 1
        return 0
    fi
    return 1
}

ensure_kernel() {
    need_cmd tar
    need_cmd git
    local kdir="$SRC_ROOT/kernel"
    if [[ -e "$kdir" ]]; then
        [[ -d "$kdir" ]] || die "Kernel source path is not a directory: $kdir"
        kernel_tree_ok "$kdir" || \
            die "Unrecognized kernel source tree state: $kdir; remove it and rerun: $0 fetch"
    else
        info "Fetching LineageOS kernel source ${FOGOS_KERNEL_COMMIT:0:12} (pinned archive)"
        local archive="$CACHE/$FOGOS_KERNEL_ARCHIVE_FILE"
        fetch_url "$FOGOS_KERNEL_ARCHIVE_URL" "$archive" "$FOGOS_KERNEL_ARCHIVE_SHA256" \
            "LineageOS kernel archive ${FOGOS_KERNEL_COMMIT:0:12}"
        mkdir -p "$SRC_ROOT"
        local tmp="$SRC_ROOT/.kernel.tmp"
        rm -rf "$tmp"
        mkdir -p "$tmp"
        info "Extracting kernel source archive"
        if ! tar -xzf "$archive" -C "$tmp" --strip-components=1; then
            rm -rf "$tmp"
            die "Failed to extract kernel source archive: $archive"
        fi
        local patch
        for patch in "$REL/src/kernel-patches/"*.patch; do
            [[ -f "$patch" ]] || { rm -rf "$tmp"; die "Missing kernel patches: $REL/src/kernel-patches"; }
            if ! GIT_CEILING_DIRECTORIES="$SRC_ROOT" git -C "$tmp" apply --whitespace=nowarn "$patch"; then
                rm -rf "$tmp"
                die "Failed to apply kernel patch: $(basename "$patch")"
            fi
        done
        if ! kernel_markers_ok "$tmp"; then
            rm -rf "$tmp"
            die "Kernel source tree is missing pinned patch markers"
        fi
        printf '%s\n' "$FOGOS_KERNEL_COMMIT" > "$tmp/.fogos-kernel-commit"
        mv "$tmp" "$kdir"
    fi
    printf '%s' "-g${FOGOS_KERNEL_COMMIT:0:12}" > "$kdir/.scmversion"
}

ensure_kernelsu() {
    need_cmd git
    local kdir="$SRC_ROOT/KernelSU"
    local patch="$REL/src/susfs-patches/local-selinux_hide-pr_debug.patch"
    if [[ ! -d "$kdir/.git" ]]; then
        [[ -e "$kdir" ]] && die "$kdir exists but is not a git repository"
        info "Fetching SukiSU-Nova ${FOGOS_KERNELSU_BRANCH} @ ${FOGOS_KERNELSU_COMMIT:0:12}"
        mkdir -p "$SRC_ROOT"
        local tmp="$SRC_ROOT/.KernelSU.tmp"
        rm -rf "$tmp"
        if ! git_clone_retry "$tmp" --depth=1 --branch "$FOGOS_KERNELSU_BRANCH" "$FOGOS_KERNELSU_REPO"; then
            die "Failed to clone KernelSU from $FOGOS_KERNELSU_REPO"
        fi
        # SukiSU's Makefile tries to unshallow over the network in a shallow clone; complete it once during the fetch stage.
        if ! retry_cmd "KernelSU unshallow fetch" git -C "$tmp" fetch --progress --unshallow origin; then
            die "Failed to fetch full KernelSU history"
        fi
        if ! git -C "$tmp" checkout -B "$FOGOS_KERNELSU_BRANCH" "$FOGOS_KERNELSU_COMMIT"; then
            die "Failed to checkout pinned KernelSU commit $FOGOS_KERNELSU_COMMIT"
        fi
        [[ "$(git -C "$tmp" rev-parse HEAD)" == "$FOGOS_KERNELSU_COMMIT" ]] || \
            die "KernelSU commit mismatch"
        mv "$tmp" "$kdir"
    fi
    [[ "$(git -C "$kdir" rev-parse HEAD)" == "$FOGOS_KERNELSU_COMMIT" ]] || \
        die "KernelSU HEAD is not the pinned commit $FOGOS_KERNELSU_COMMIT: $kdir"
    if ! git -C "$kdir" apply -R --check "$patch" 2>/dev/null; then
        [[ -z "$(git -C "$kdir" status --porcelain)" ]] || \
            die "KernelSU work tree has unexpected changes; refusing to continue: $kdir"
        info "Applying pinned KernelSU patch $(basename "$patch")"
        git -C "$kdir" apply "$patch"
    fi
    local changed
    changed="$(git -C "$kdir" diff --name-only)"
    [[ -z "$changed" || "$changed" == "kernel/feature/selinux_hide.c" ]] || \
        die "Unexpected KernelSU changes: $changed"
}

ensure_clang() {
    need_cmd git
    local cdir="$SRC_ROOT/toolchain/clang"
    local bin="$cdir/$FOGOS_CLANG_DIR/bin/clang"
    if [[ -x "$bin" ]]; then
        return 0
    fi
    [[ -e "$cdir" ]] && die "$cdir exists but is missing $FOGOS_CLANG_DIR/bin/clang"
    info "Fetching AOSP prebuilt clang ${FOGOS_CLANG_DIR} @ ${FOGOS_CLANG_COMMIT:0:12}"
    mkdir -p "$SRC_ROOT/toolchain"
    local tmp="$SRC_ROOT/toolchain/.clang.tmp"
    local attempt=1
    while true; do
        rm -rf -- "$tmp"
        if git init "$tmp" &&
           git -C "$tmp" remote add origin "$FOGOS_CLANG_REPO" &&
           git -C "$tmp" fetch --progress --depth=1 --filter=blob:none --no-tags origin "$FOGOS_CLANG_COMMIT" &&
           git -C "$tmp" sparse-checkout init --cone &&
           git -C "$tmp" sparse-checkout set "$FOGOS_CLANG_DIR" &&
           git -C "$tmp" checkout FETCH_HEAD; then
            break
        fi
        if (( attempt >= NET_RETRIES )); then
            die "Failed to fetch clang toolchain from $FOGOS_CLANG_REPO"
        fi
        echo "==> clang fetch/checkout failed (attempt $attempt/$NET_RETRIES); retrying in ${NET_RETRY_DELAY}s" >&2
        sleep "$NET_RETRY_DELAY"
        attempt=$((attempt + 1))
    done
    [[ "$(git -C "$tmp" rev-parse HEAD)" == "$FOGOS_CLANG_COMMIT" ]] || \
        die "clang prebuilt commit mismatch"
    [[ -x "$tmp/$FOGOS_CLANG_DIR/bin/clang" ]] || \
        die "clang toolchain is missing $FOGOS_CLANG_DIR/bin/clang"
    mv "$tmp" "$cdir"
}

ensure_payload_dumper() {
    local bin="$TOOLS/payload-dumper-go"
    if sha_ok "$bin" "$FOGOS_PAYLOAD_DUMPER_BIN_SHA256"; then
        return 0
    fi
    local tgz="$CACHE/$FOGOS_PAYLOAD_DUMPER_FILE"
    fetch_url "$FOGOS_PAYLOAD_DUMPER_URL" "$tgz" "$FOGOS_PAYLOAD_DUMPER_SHA256" \
        "payload-dumper-go 2.1.0"
    need_cmd tar
    rm -rf "$TOOLS/.pd"
    mkdir -p "$TOOLS/.pd"
    tar -xzf "$tgz" -C "$TOOLS/.pd" payload-dumper-go
    install -m 755 "$TOOLS/.pd/payload-dumper-go" "$bin"
    rm -rf "$TOOLS/.pd"
    sha_ok "$bin" "$FOGOS_PAYLOAD_DUMPER_BIN_SHA256" || die "payload-dumper-go checksum mismatch"
}

ensure_magiskboot() {
    local bin="$TOOLS/magiskboot"
    if sha_ok "$bin" "$FOGOS_MAGISKBOOT_SHA256"; then
        return 0
    fi
    local apk="$CACHE/$FOGOS_MAGISK_APK_FILE"
    fetch_url "$FOGOS_MAGISK_APK_URL" "$apk" "$FOGOS_MAGISK_APK_SHA256" \
        "Magisk v31.1 APK (extract magiskboot)"
    mkdir -p "$TOOLS"
    if command -v unzip >/dev/null 2>&1; then
        unzip -p "$apk" lib/x86_64/libmagiskboot.so > "$TOOLS/magiskboot.tmp"
    else
        need_cmd python3
        python3 -c 'import sys, zipfile; open(sys.argv[2], "wb").write(zipfile.ZipFile(sys.argv[1]).read("lib/x86_64/libmagiskboot.so"))' \
            "$apk" "$TOOLS/magiskboot.tmp"
    fi
    chmod 755 "$TOOLS/magiskboot.tmp"
    sha_ok "$TOOLS/magiskboot.tmp" "$FOGOS_MAGISKBOOT_SHA256" || \
        die "magiskboot checksum mismatch"
    mv "$TOOLS/magiskboot.tmp" "$bin"
}

ensure_avbroot() {
    local bin="$TOOLS/avbroot"
    if sha_ok "$bin" "$FOGOS_AVBROOT_BIN_SHA256"; then
        return 0
    fi
    local zip="$CACHE/$FOGOS_AVBROOT_FILE"
    fetch_url "$FOGOS_AVBROOT_URL" "$zip" "$FOGOS_AVBROOT_ZIP_SHA256" \
        "avbroot $FOGOS_AVBROOT_VERSION"
    mkdir -p "$TOOLS"
    rm -f "$TOOLS/avbroot.tmp"
    if command -v unzip >/dev/null 2>&1; then
        unzip -p "$zip" avbroot > "$TOOLS/avbroot.tmp"
    else
        need_cmd python3
        python3 -c 'import sys, zipfile; open(sys.argv[2], "wb").write(zipfile.ZipFile(sys.argv[1]).read("avbroot"))' \
            "$zip" "$TOOLS/avbroot.tmp"
    fi
    chmod 755 "$TOOLS/avbroot.tmp"
    sha_ok "$TOOLS/avbroot.tmp" "$FOGOS_AVBROOT_BIN_SHA256" || \
        die "avbroot checksum mismatch"
    mv "$TOOLS/avbroot.tmp" "$bin"
}

ensure_ota() {
    if [[ -n "${FOGOS_OTA_ZIP:-}" ]]; then
        [[ -f "$FOGOS_OTA_ZIP" ]] || die "FOGOS_OTA_ZIP does not exist: $FOGOS_OTA_ZIP"
        sha_ok "$FOGOS_OTA_ZIP" "$FOGOS_OTA_SHA256" || die "FOGOS_OTA_ZIP SHA-256 mismatch"
        OTA_PATH="$FOGOS_OTA_ZIP"
    else
        OTA_PATH="$CACHE/$FOGOS_OTA_FILE"
        fetch_url "$FOGOS_OTA_URL" "$OTA_PATH" "$FOGOS_OTA_SHA256" \
            "LineageOS 24.0 20261226 OTA"
    fi
}

cmd_doctor() {
    local missing=0
    info "Host tools"
    if command -v podman >/dev/null 2>&1; then
        echo "  [ok] $(podman --version)"
    else
        echo "  [missing] podman"; missing=1
    fi
    for c in git curl tar sha256sum; do
        if command -v "$c" >/dev/null 2>&1; then
            echo "  [ok] $c: $(command -v "$c")"
        else
            echo "  [missing] $c"; missing=1
        fi
    done
    if command -v unzip >/dev/null 2>&1 || command -v python3 >/dev/null 2>&1; then
        echo "  [ok] unzip or python3"
    else
        echo "  [missing] unzip / python3"; missing=1
    fi
    [[ "$(uname -m)" == "x86_64" ]] || echo "  [warn] Architecture is $(uname -m); rootfs and tools are pinned for x86_64"

    local mark
    report() { # <label> <command...>
        local label="$1"
        shift
        if "$@" >/dev/null 2>&1; then mark="[ok]"; else mark="[--]"; fi
        printf '  %s %s\n' "$mark" "$label"
    }
    info "Build inputs (source dir: $SRC_ROOT)"
    report "src/versions.lock" test -f "$LOCK"
    report "mirrors.conf" test -f "$MIRRORS"
    report "src/fogos.config" test -f "$REL/src/fogos.config"
    report "src/Containerfile" test -f "$REL/src/Containerfile"
    report "kernel source $SRC_ROOT/kernel" kernel_tree_ok "$SRC_ROOT/kernel"
    report "KernelSU source $SRC_ROOT/KernelSU" test -d "$SRC_ROOT/KernelSU/.git"
    report "clang $FOGOS_CLANG_DIR" test -x "$SRC_ROOT/toolchain/clang/$FOGOS_CLANG_DIR/bin/clang"
    report "Ubuntu base image $BASE_IMAGE" podman image exists "$BASE_IMAGE"
    report "compile image $IMAGE" podman image exists "$IMAGE"
    report "payload-dumper-go" sha_ok "$TOOLS/payload-dumper-go" "$FOGOS_PAYLOAD_DUMPER_BIN_SHA256"
    report "magiskboot" sha_ok "$TOOLS/magiskboot" "$FOGOS_MAGISKBOOT_SHA256"
    report "avbroot $FOGOS_AVBROOT_VERSION" sha_ok "$TOOLS/avbroot" "$FOGOS_AVBROOT_BIN_SHA256"
    report "signing keys $KEY_DIR" test -f "$KEY_DIR/avb.key" -a -f "$KEY_DIR/ota.key" -a -f "$KEY_DIR/ota.crt"
    if [[ -n "${FOGOS_OTA_ZIP:-}" ]]; then
        report "OTA zip ($FOGOS_OTA_ZIP)" test -f "$FOGOS_OTA_ZIP"
    else
        report "OTA zip ($CACHE/$FOGOS_OTA_FILE)" test -f "$CACHE/$FOGOS_OTA_FILE"
    fi
    info "Effective download configuration (mirrors: $MIRRORS)"
    echo "  GitHub mirror:  ${FOGOS_GITHUB_MIRROR:-official direct (github.com)}"
    echo "  LineageOS OTA:  $FOGOS_OTA_URL"
    echo "  clang repo:     $FOGOS_CLANG_REPO"
    echo "  Ubuntu Base:    $FOGOS_UBUNTU_BASE_URL"
    [[ $missing -eq 0 ]] || die "Missing required host tools"
    echo "OK: doctor passed ([--] items are not ready yet; build.sh bootstrap / fetch / image / boot / sign will get them as needed)"
}

cmd_fetch() {
    ensure_kernel
    ensure_kernelsu
    ensure_clang
    ensure_payload_dumper
    ensure_magiskboot
    ensure_avbroot
    ensure_ota
    info "Sources and tools ready: $SRC_ROOT"
}

cmd_image() {
    need_cmd podman
    ensure_base_image
    info "Building compile image $IMAGE from $BASE_IMAGE"
    podman build \
        --pull=false \
        --build-arg "BASE_IMAGE=$BASE_IMAGE" \
        -f "$REL/src/Containerfile" \
        -t "$IMAGE" \
        "$REL/src"
}

cmd_bootstrap() {
    cmd_doctor
    cmd_fetch
    cmd_image
}

cmd_kernel() {
    need_cmd podman
    ensure_kernel
    ensure_kernelsu
    ensure_clang
    podman image exists "$IMAGE" || die "Image $IMAGE does not exist; run first: $0 image"
    mkdir -p "$BUILD"
    rm -rf "$OUT"
    mkdir -p "$OUT"
    rm -f "$BUILD/build.podman.log"

    local inner
    inner=$(cat <<'EOS'
set -euo pipefail
cp /release-src/fogos.config /build/out/.config
cd /src/kernel
scripts/config --file /build/out/.config \
  -e KSU \
  -e KSU_SUSFS \
  -e KSU_SUSFS_INLINE_HOOK \
  -e KSU_SUSFS_SUS_PATH \
  -e KSU_SUSFS_SUS_MOUNT \
  -e KSU_SUSFS_SUS_KSTAT \
  -e KSU_SUSFS_SPOOF_UNAME \
  -e KSU_SUSFS_ENABLE_LOG \
  -e KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS \
  -e KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG \
  -e KSU_SUSFS_OPEN_REDIRECT \
  -e KSU_SUSFS_SUS_MAP \
  -e KSU_SUSFS_PRIORITY_UID_FILTER \
  -e KSU_LSM_SECURITY_HOOKS \
  -d KSU_FEATURE_ADBROOT \
  -d KSU_TAMPER_SYSCALL_TABLE \
  -d KSU_HACK_ARM64_BRANCH_LINK \
  -d CC_WERROR \
  -d DEBUG_INFO \
  -d DEBUG_INFO_DWARF4

export PATH="/src/toolchain/clang/clang-r596125/bin:$PATH"
M="make -C /src/kernel O=/build/out ARCH=arm64 LLVM=1"
$M olddefconfig
release="$($M -s kernelrelease)"
echo "kernelrelease: $release"
[[ "$release" == "$EXPECTED_RELEASE" ]] || { echo "vermagic mismatch: expected $EXPECTED_RELEASE" >&2; exit 1; }
$M -j"${JOBS:-$(nproc)}" Image 2>&1 | tee /build/build.podman.log
grep -q 'SUSFS_VERSION: v2.4.0' /build/build.podman.log
grep -q 'using SUSFS_INLINE_HOOK' /build/build.podman.log
ls -l /build/out/arch/arm64/boot/Image
sha256sum /build/out/arch/arm64/boot/Image
EOS
)

    info "Compiling kernel in container ($JOBS jobs, --network=none)"
    podman run --rm \
        --userns=keep-id \
        --network=none \
        -e JOBS="$JOBS" \
        -e EXPECTED_RELEASE="$FOGOS_KERNEL_VERMAGIC" \
        -v "$SRC_ROOT:/src" \
        -v "$REL/src:/release-src:ro" \
        -v "$BUILD:/build" \
        -w /src \
        "$IMAGE" bash -euo pipefail -c "$inner"
}

cmd_boot() {
    ensure_payload_dumper
    ensure_magiskboot
    ensure_ota
    local image="$OUT/arch/arm64/boot/Image"
    [[ -f "$image" ]] || die "Missing kernel image $image; run first: $0 kernel"
    mkdir -p "$BUILD"
    rm -rf "$BUILD/bootwork"
    rm -f "$BUILD/boot-stock.img" "$BUILD/boot-ksu.img" "$BUILD/boot.log" "$BUILD/ota-extract.log"
    local work="$BUILD/bootwork"
    mkdir -p "$work/ota-out" "$work/unpack-stock" "$work/unpack-new"

    info "Extracting stock boot.img from OTA"
    "$TOOLS/payload-dumper-go" -p boot -o "$work/ota-out" "$OTA_PATH" 2>&1 | tee "$BUILD/ota-extract.log"
    cp "$work/ota-out/boot.img" "$work/boot-src.img"
    sha_ok "$work/boot-src.img" "$FOGOS_STOCK_BOOT_SHA256" || die "Extracted stock boot.img SHA-256 does not match versions.lock"
    cp "$work/boot-src.img" "$BUILD/boot-stock.img"

    info "Repacking boot.img (kernel replacement only)"
    (
        cd "$work"
        "$TOOLS/magiskboot" unpack boot-src.img
        cp "$image" kernel
        "$TOOLS/magiskboot" repack boot-src.img "$BUILD/boot-ksu.img"
    ) 2>&1 | tee "$BUILD/boot.log"

    info "Verifying only the kernel changed"
    (cd "$work/unpack-stock" && "$TOOLS/magiskboot" unpack "$BUILD/boot-stock.img") 2>&1 | tee -a "$BUILD/boot.log"
    (cd "$work/unpack-new" && "$TOOLS/magiskboot" unpack "$BUILD/boot-ksu.img") 2>&1 | tee -a "$BUILD/boot.log"
    cmp -s "$work/unpack-stock/ramdisk.cpio" "$work/unpack-new/ramdisk.cpio" || \
        die "New boot ramdisk differs from stock"
    cmp -s "$work/unpack-new/kernel" "$image" || \
        die "Kernel in new boot does not match build output"

    info "Done"
    ls -l "$BUILD/boot-stock.img" "$BUILD/boot-ksu.img"
    sha256sum "$BUILD/boot-stock.img" "$BUILD/boot-ksu.img"
    echo "Next step (create and verify signed OTA):"
    echo "  $0 sign"
}

cmd_sign() {
    ensure_avbroot
    ensure_ota
    local boot="$BUILD/boot-ksu.img"
    [[ -f "$boot" ]] || die "Missing $boot; run first: $0 boot"
    local key
    for key in avb.key ota.key ota.crt avb_pkmd.bin; do
        [[ -f "$KEY_DIR/$key" ]] || \
            die "Missing signing file $KEY_DIR/$key; run first: $SCRIPT_DIR/relock.sh keys $KEY_DIR"
    done
    local out="$BUILD/$FOGOS_OTA_RELOCK_FILE"
    local tmp="$out.tmp"
    rm -f "$tmp"
    SIGN_TMP="$tmp"
    trap 'rm -f "${SIGN_TMP:-}"' EXIT

    info "Signing full OTA (avbroot $FOGOS_AVBROOT_VERSION, keys: $KEY_DIR)"
    AVBROOT="$TOOLS/avbroot" "$SCRIPT_DIR/relock.sh" patch \
        "$OTA_PATH" "$boot" "$KEY_DIR" "$tmp"
    info "Verifying signed OTA"
    AVBROOT="$TOOLS/avbroot" "$SCRIPT_DIR/relock.sh" verify "$tmp" "$KEY_DIR"
    mv "$tmp" "$out"
    trap - EXIT
    info "Done: $out"
    ls -l "$out"
    sha256sum "$out"
}

case "${1:-}" in
    doctor)    shift; cmd_doctor "$@" ;;
    fetch)     shift; cmd_fetch "$@" ;;
    image)     shift; cmd_image "$@" ;;
    bootstrap) shift; cmd_bootstrap "$@" ;;
    kernel)    shift; cmd_kernel "$@" ;;
    boot)      shift; cmd_boot "$@" ;;
    sign)      shift; cmd_sign "$@" ;;
    all)       shift; cmd_fetch "$@"; cmd_image "$@"; cmd_kernel "$@"; cmd_boot "$@"; cmd_sign "$@" ;;
    -h|--help) usage 0 ;;
    *)         usage 1 ;;
esac
