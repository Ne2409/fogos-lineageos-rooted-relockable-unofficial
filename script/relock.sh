#!/usr/bin/env bash
# SPDX-License-Identifier: ISC
# Host-side AVB re-lock helper.
#
# Host-side only: generate keys, re-sign OTA, verify, extract fastboot images.
# Never runs adb or fastboot. Flashing and re-locking are done by the device owner
# following README Appendix C.
#
# Usage:
#   relock.sh keys    <keys-dir>
#   relock.sh patch   <orig-ota.zip> <boot-ksu.img> <keys-dir> <out-patched.zip>
#   relock.sh verify  <ota.zip> <keys-dir>
#   relock.sh extract <ota.zip> <out-dir>
#   relock.sh demo
#
# Passphrase priority: AVB_PASS / OTA_PASS environment variables (demo/automation only)
#                   -> AVB_PASS_FILE / OTA_PASS_FILE passphrase files
#                   -> avb.pass / ota.pass in keys-dir (default for release keys)
#                   -> otherwise avbroot prompts interactively.

set -euo pipefail

BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REL="$BASE/.."
REPO="$BASE/../.."
DEV="$REPO/develop"
if [[ -z "${AVBROOT:-}" ]]; then
    for candidate in \
        "$REL/build/tools/avbroot" \
        "$BASE/bin/avbroot" \
        "$DEV/relock-demo/bin/avbroot"; do
        if [[ -x "$candidate" ]]; then AVBROOT="$candidate"; break; fi
    done
    AVBROOT="${AVBROOT:-$REL/build/tools/avbroot}"
fi

die() { echo "relock.sh: $*" >&2; exit 1; }

usage() {
    sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'
    exit "${1:-0}"
}

cmd_keys() {
    local dir="${1:-}"
    [[ -n "$dir" ]] || die "Usage: relock.sh keys <keys-dir>"
    [[ -x "$AVBROOT" ]] || die "avbroot not found: $AVBROOT"
    [[ -e "$dir/avb.key" || -e "$dir/ota.key" ]] && die "Refusing to overwrite existing keys: $dir"

    local avb_pass=() ota_pass=()
    if [[ -n "${AVB_PASS:-}" ]]; then
        avb_pass=(--pass-env-var AVB_PASS)
    elif [[ -n "${AVB_PASS_FILE:-}" ]]; then
        avb_pass=(--pass-file "$AVB_PASS_FILE")
    fi
    if [[ -n "${OTA_PASS:-}" ]]; then
        ota_pass=(--pass-env-var OTA_PASS)
    elif [[ -n "${OTA_PASS_FILE:-}" ]]; then
        ota_pass=(--pass-file "$OTA_PASS_FILE")
    fi

    mkdir -p "$dir"
    chmod 700 "$dir"
    "$AVBROOT" key generate-key -t rsa4096 -o "$dir/avb.key" "${avb_pass[@]}"
    "$AVBROOT" key generate-key -t rsa4096 -o "$dir/ota.key" "${ota_pass[@]}"
    chmod 600 "$dir/avb.key" "$dir/ota.key"
    "$AVBROOT" key encode-avb -k "$dir/avb.key" "${avb_pass[@]}" -o "$dir/avb_pkmd.bin"
    "$AVBROOT" key generate-cert -k "$dir/ota.key" "${ota_pass[@]}" -o "$dir/ota.crt"

    echo "Keys generated in $dir:"
    echo "  avb.key / avb_pkmd.bin  -> bootloader (fastboot flash avb_custom_key avb_pkmd.bin)"
    echo "  ota.key / ota.crt       -> OTA signing (otacerts.zip in system and recovery)"
    echo "Warning: losing avb.key or ota.key means no future OTA signing; unlocking will wipe data."
    echo "         Do not store private keys on the phone; keep an encrypted offline backup."
}

cmd_patch() {
    local ota="${1:-}" boot="${2:-}" keys="${3:-}" out="${4:-}"
    [[ -n "$out" ]] || die "Usage: relock.sh patch <orig-ota.zip> <boot-ksu.img> <keys-dir> <out-patched.zip>"
    [[ -f "$ota" ]] || die "OTA not found: $ota"
    [[ -f "$boot" ]] || die "Boot image not found: $boot"
    [[ -f "$keys/avb.key" && -f "$keys/ota.key" && -f "$keys/ota.crt" ]] || die "Incomplete keys: $keys"
    [[ -e "$out" ]] && die "Output already exists; refusing to overwrite: $out"
    [[ -x "$AVBROOT" ]] || die "avbroot not found: $AVBROOT"

    local avb_pass=() ota_pass=()
    if [[ -n "${AVB_PASS:-}" ]]; then
        avb_pass=(--pass-avb-env-var AVB_PASS)
    elif [[ -n "${AVB_PASS_FILE:-}" ]]; then
        avb_pass=(--pass-avb-file "$AVB_PASS_FILE")
    elif [[ -f "$keys/avb.pass" ]]; then
        avb_pass=(--pass-avb-file "$keys/avb.pass")
    fi
    if [[ -n "${OTA_PASS:-}" ]]; then
        ota_pass=(--pass-ota-env-var OTA_PASS)
    elif [[ -n "${OTA_PASS_FILE:-}" ]]; then
        ota_pass=(--pass-ota-file "$OTA_PASS_FILE")
    elif [[ -f "$keys/ota.pass" ]]; then
        ota_pass=(--pass-ota-file "$keys/ota.pass")
    fi

    mkdir -p "$(dirname "$out")"
    "$AVBROOT" ota patch \
        --input "$ota" \
        --output "$out" \
        --key-avb "$keys/avb.key" \
        --key-ota "$keys/ota.key" \
        --cert-ota "$keys/ota.crt" \
        "${avb_pass[@]}" "${ota_pass[@]}" \
        --prepatched "$boot" \
        --clear-vbmeta-flags
    echo "Done: $out"
}

cmd_verify() {
    local ota="${1:-}" keys="${2:-}"
    [[ -n "$keys" ]] || die "Usage: relock.sh verify <ota.zip> <keys-dir>"
    [[ -f "$ota" ]] || die "OTA not found: $ota"
    [[ -f "$keys/ota.crt" && -f "$keys/avb_pkmd.bin" ]] || die "Missing ota.crt / avb_pkmd.bin: $keys"
    "$AVBROOT" ota verify \
        --input "$ota" \
        --cert-ota "$keys/ota.crt" \
        --public-key-avb "$keys/avb_pkmd.bin"
}

cmd_extract() {
    local ota="${1:-}" dir="${2:-}"
    [[ -n "$dir" ]] || die "Usage: relock.sh extract <ota.zip> <out-dir>"
    [[ -f "$ota" ]] || die "OTA not found: $ota"
    mkdir -p "$dir"
    "$AVBROOT" ota extract --input "$ota" --directory "$dir" --fastboot
    echo "Fastboot images extracted to: $dir"
    echo "See README Appendix C.4 for device steps (performed by the device owner)."
}

cmd_demo() {
    # Offline demo: 20261212 official full OTA + corresponding 20261212 SukiSU boot + one-time demo keys.
    local demo="$DEV/relock-demo"
    local ota="$DEV/ota/lineage-24.0-20261212-nightly-fogos-signed.zip"
    local boot="$DEV/bootwork/boot-ksu-20261212.img"
    local keys="$demo/demo-keys"
    local out="$demo/demo-out/lineage-24.0-20261212-nightly-fogos-relock-demo.zip"

    export AVB_PASS="${AVB_PASS:-demo-avb-pass}"
    export OTA_PASS="${OTA_PASS:-demo-ota-pass}"

    [[ -f "$ota" ]] || die "Missing $ota"
    [[ -f "$boot" ]] || die "Missing $boot"
    if [[ ! -d "$keys" ]]; then
        cmd_keys "$keys"
        printf 'DEMO KEYS ONLY - generated for offline pipeline demo; DO NOT flash to a device.\n' \
            > "$keys/DO_NOT_USE_ON_DEVICE"
    fi
    [[ -e "$out" ]] || cmd_patch "$ota" "$boot" "$keys" "$out"
    cmd_verify "$out" "$keys"
}

case "${1:-}" in
    keys)          shift; cmd_keys "$@" ;;
    patch)         shift; cmd_patch "$@" ;;
    verify)        shift; cmd_verify "$@" ;;
    extract)       shift; cmd_extract "$@" ;;
    demo)          shift; cmd_demo "$@" ;;
    -h|--help)     usage 0 ;;
    *)             usage 1 ;;
esac
