#!/usr/bin/env bash
# SPDX-License-Identifier: ISC
# Clean fogos build contents (project build directory only; never touches keys or source trees).
#
# Usage:
#   clean.sh [options]
#
# Options:
#   --all             Default. Remove all known build contents (outputs, cache, tools, local sources); keep unknown entries
#   --artifacts       Remove build outputs and logs only
#   --cache           Remove known download caches (keep unknown files)
#   --tools           Remove installed known tools (keep unknown files)
#   --src             Remove downloaded source tree build/src
#   --purge           Remove everything under build/, including unknown/manual entries
#   --dry-run         Show what would be removed/kept and its size; delete nothing
#   -y, --yes         Skip confirmation prompt
#   -h, --help        Show this help
#
# Environment:
#   FOGOS_BUILD_DIR   Build directory (default: build/)
#   FOGOS_KEY_DIR     Extra signing key directory to protect (key/ is always protected)
#
# Notes: Unknown entries are kept and listed. Keys in key/ or FOGOS_KEY_DIR are
#        managed manually only and are never removed, moved, or overwritten.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REL="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD="${FOGOS_BUILD_DIR:-$REL/build}"
LOCK="$REL/src/versions.lock"

DRY_RUN=0
ASSUME_YES=0
MODE_ALL=0
MODE_PURGE=0
CLEAN_ARTIFACTS=0
CLEAN_CACHE=0
CLEAN_TOOLS=0
CLEAN_SRC=0

die() { echo "clean.sh: $*" >&2; exit 1; }
info() { echo "==> $*"; }

usage() {
    cat <<'EOF'
Clean fogos build contents (build/ directory only; keys and source trees are never touched).

Usage:
  clean.sh [options]

Options:
  --all             Default. Remove all known build contents (outputs, cache, tools, local sources); keep unknown entries
  --artifacts       Remove build outputs and logs only
  --cache           Remove known download caches (keep unknown files)
  --tools           Remove installed known tools (keep unknown files)
  --src             Remove downloaded source tree build/src
  --purge           Remove everything under build/, including unknown/manual entries
  --dry-run         Show what would be removed/kept and its size; delete nothing
  -y, --yes         Skip confirmation prompt
  -h, --help        Show this help

Environment:
  FOGOS_BUILD_DIR   Build directory (default: build/)
  FOGOS_KEY_DIR     Extra signing key directory to protect (key/ is always protected)

Notes:
  - Unknown files and directories are kept and listed; --purge removes them too.
  - Keys are managed manually only. No mode removes, moves, or overwrites keys in
    key/ or FOGOS_KEY_DIR.
EOF
}

for arg in "$@"; do
    case "$arg" in
        --all)         MODE_ALL=1 ;;
        --purge)       MODE_PURGE=1 ;;
        --artifacts)   CLEAN_ARTIFACTS=1 ;;
        --cache)       CLEAN_CACHE=1 ;;
        --tools)       CLEAN_TOOLS=1 ;;
        --src)         CLEAN_SRC=1 ;;
        --dry-run)     DRY_RUN=1 ;;
        -y|--yes)      ASSUME_YES=1 ;;
        -h|--help)     usage; exit 0 ;;
        *)             die "Unknown option: $arg (see --help)" ;;
    esac
done

if [[ $MODE_PURGE -eq 1 ]]; then
    if [[ $MODE_ALL -eq 1 || $CLEAN_ARTIFACTS -eq 1 || $CLEAN_CACHE -eq 1 || $CLEAN_TOOLS -eq 1 || $CLEAN_SRC -eq 1 ]]; then
        die "--purge cannot be combined with other cleanup options"
    fi
elif [[ $MODE_ALL -eq 0 && $CLEAN_ARTIFACTS -eq 0 && $CLEAN_CACHE -eq 0 && $CLEAN_TOOLS -eq 0 && $CLEAN_SRC -eq 0 ]]; then
    MODE_ALL=1
fi
if [[ $MODE_ALL -eq 1 ]]; then
    CLEAN_ARTIFACTS=1
    CLEAN_CACHE=1
    CLEAN_TOOLS=1
    CLEAN_SRC=1
fi

# Safety check: only allow cleaning an explicit build directory; the build directory must never overlap with any key directory.
BUILD_ABS="$(readlink -m "$BUILD")"
REL_ABS="$(readlink -m "$REL")"
KEY_DIRS=("$(readlink -m "$REL/key")")
if [[ -n "${FOGOS_KEY_DIR:-}" ]]; then
    KEY_DIRS+=("$(readlink -m "$FOGOS_KEY_DIR")")
fi
[[ -n "$BUILD_ABS" && "$BUILD_ABS" != "/" ]] || die "Refusing to clean the root directory"
[[ "$BUILD_ABS" != "$HOME" && "$BUILD_ABS" != "$REL_ABS" ]] || die "Refusing to clean $BUILD_ABS"
[[ "$BUILD_ABS" != "$REL_ABS/src" && "$BUILD_ABS" != "$REL_ABS/script" ]] || \
    die "Refusing to clean source/script directory: $BUILD_ABS"
for key_abs in "${KEY_DIRS[@]}"; do
    [[ -n "$key_abs" && "$key_abs" != "/" ]] || die "Invalid key directory: $key_abs"
    case "$BUILD_ABS/" in
        "$key_abs/"*) die "Refusing to clean: build directory is inside key directory: $BUILD_ABS" ;;
    esac
    case "$key_abs/" in
        "$BUILD_ABS/"*) die "Refusing to clean: build directory contains key directory $key_abs: $BUILD_ABS" ;;
    esac
done
if [[ -z "${FOGOS_BUILD_DIR:-}" && "$BUILD_ABS" != "$REL_ABS/build" ]]; then
    die "Invalid build directory: $BUILD_ABS"
fi

if [[ ! -d "$BUILD_ABS" ]]; then
    echo "clean.sh: $BUILD_ABS does not exist; nothing to clean"
    exit 0
fi

# Read managed cache filenames from versions.lock; fixed tools/artifacts can still be cleaned if the lock file is missing.
if [[ -f "$LOCK" ]]; then
    # shellcheck source=../src/versions.lock
    source "$LOCK"
fi

CACHE_NAMES=(
    "${FOGOS_OTA_FILE:-}"
    "${FOGOS_UBUNTU_BASE_FILE:-}"
    "${FOGOS_PAYLOAD_DUMPER_FILE:-}"
    "${FOGOS_MAGISK_APK_FILE:-}"
    "${FOGOS_AVBROOT_FILE:-}"
)
TOOL_NAMES=(payload-dumper-go magiskboot avbroot)
TOOL_TEMP_NAMES=(.pd magiskboot.tmp avbroot.tmp)
ARTIFACT_NAMES=(
    out
    bootwork
    boot-stock.img
    boot-ksu.img
    boot.log
    build.podman.log
    ota-extract.log
)

declare -a TARGETS=()
declare -a UNKNOWN=()
declare -A TARGET_SET=()

add_target() {
    local path="${1:-}"
    [[ -n "$path" ]] || return 0
    [[ -e "$path" || -L "$path" ]] || return 0
    [[ -n "${TARGET_SET[$path]:-}" ]] && return 0
    TARGET_SET["$path"]=1
    TARGETS+=("$path")
}

collect_artifacts() {
    local name entry
    for name in "${ARTIFACT_NAMES[@]}"; do
        add_target "$BUILD_ABS/$name"
    done
    while IFS= read -r -d '' entry; do
        add_target "$entry"
    done < <(find "$BUILD_ABS" -mindepth 1 -maxdepth 1 \
        \( -name 'lineage-*-nightly-fogos-relock.zip' -o -name 'lineage-*-nightly-fogos-relock.zip.tmp' \) -print0)
}

collect_cache() {
    local dir="$BUILD_ABS/cache" entry name
    local -A managed=()
    [[ -d "$dir" ]] || return 0
    for name in "${CACHE_NAMES[@]}"; do
        [[ -n "$name" ]] && managed["$name"]=1
    done
    while IFS= read -r -d '' entry; do
        name="${entry##*/}"
        if [[ -n "${managed[$name]:-}" || "$name" == *.part ]]; then
            add_target "$entry"
        else
            UNKNOWN+=("$entry")
        fi
    done < <(find "$dir" -mindepth 1 -maxdepth 1 -print0)
}

collect_tools() {
    local dir="$BUILD_ABS/tools" entry name
    local -A managed=()
    [[ -d "$dir" ]] || return 0
    for name in "${TOOL_NAMES[@]}" "${TOOL_TEMP_NAMES[@]}"; do
        managed["$name"]=1
    done
    while IFS= read -r -d '' entry; do
        name="${entry##*/}"
        if [[ -n "${managed[$name]:-}" ]]; then
            add_target "$entry"
        else
            UNKNOWN+=("$entry")
        fi
    done < <(find "$dir" -mindepth 1 -maxdepth 1 -print0)
}

scan_top_unknown() {
    local entry name
    while IFS= read -r -d '' entry; do
        name="${entry##*/}"
        case "$name" in
            out|bootwork|boot-stock.img|boot-ksu.img|boot.log|build.podman.log|ota-extract.log|cache|tools|src) ;;
            lineage-*-nightly-fogos-relock.zip|lineage-*-nightly-fogos-relock.zip.tmp) ;;
            *) UNKNOWN+=("$entry") ;;
        esac
    done < <(find "$BUILD_ABS" -mindepth 1 -maxdepth 1 -print0)
}

if [[ $MODE_PURGE -eq 1 ]]; then
    while IFS= read -r -d '' entry; do
        add_target "$entry"
    done < <(find "$BUILD_ABS" -mindepth 1 -maxdepth 1 -print0)
else
    [[ $CLEAN_ARTIFACTS -eq 1 ]] && collect_artifacts
    [[ $CLEAN_CACHE -eq 1 ]] && collect_cache
    [[ $CLEAN_TOOLS -eq 1 ]] && collect_tools
    [[ $CLEAN_SRC -eq 1 ]] && add_target "$BUILD_ABS/src"
    scan_top_unknown
fi

if [[ ${#UNKNOWN[@]} -gt 0 ]]; then
    echo "==> Unrecognized entries (kept):"
    for entry in "${UNKNOWN[@]}"; do
        echo "  [keep] $entry"
    done
fi

if [[ ${#TARGETS[@]} -eq 0 ]]; then
    echo "clean.sh: no known build contents to clean in $BUILD_ABS"
    exit 0
fi

assert_not_key_path() {
    local target="$1/" key_abs
    for key_abs in "${KEY_DIRS[@]}"; do
        case "$target" in
            "$key_abs/"*) die "Internal error: refusing to touch key path: $1" ;;
        esac
        case "$key_abs/" in
            "$target"*) die "Internal error: refusing to touch path containing a key directory: $1" ;;
        esac
    done
}

total_kib=0
for target in "${TARGETS[@]}"; do
    assert_not_key_path "$target"
    kib="$(du -sk "$target" 2>/dev/null | awk '{print $1}')"
    total_kib=$((total_kib + ${kib:-0}))
    if [[ $DRY_RUN -eq 1 ]]; then
        echo "  [dry-run] $target (${kib:-0} KiB)"
    else
        echo "  [delete] $target"
    fi
done
info "Total to remove: ~$((total_kib / 1024)) MiB in $BUILD_ABS"

if [[ $DRY_RUN -eq 1 ]]; then
    info "--dry-run: no files were deleted"
    exit 0
fi

if [[ $ASSUME_YES -eq 0 && -t 0 ]]; then
    read -r -p "Delete the build contents above? [y/N] " ans
    case "$ans" in
        y|Y|yes|YES) ;;
        *) echo "Cancelled"; exit 1 ;;
    esac
fi

for target in "${TARGETS[@]}"; do
    assert_not_key_path "$target"
    rm -rf -- "$target"
done

# Remove empty directories once known files inside them have been cleared (keep them if unknown files remain).
[[ $CLEAN_CACHE -eq 1 && -d "$BUILD_ABS/cache" ]] && rmdir "$BUILD_ABS/cache" 2>/dev/null || true
[[ $CLEAN_TOOLS -eq 1 && -d "$BUILD_ABS/tools" ]] && rmdir "$BUILD_ABS/tools" 2>/dev/null || true

info "Cleanup complete: $BUILD_ABS"
