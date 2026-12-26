<!-- SPDX-License-Identifier: ISC -->
# Moto G34 5G (fogos) LineageOS 24.0: SukiSU-Nova + SUSFS Kernel and Self-Signed OTA

This project builds a kernel with SukiSU-Nova and SUSFS integrated for the specified LineageOS 24.0 release, repacks the boot image, and re-signs and verifies a complete AVB/OTA package using user-owned signing keys.

| Item | Description |
|---|---|
| Target device | Motorola Moto G34 5G (codename `fogos`, SM6375) |
| Target ROM | LineageOS 24.0 `24.0-20261226-NIGHTLY-fogos` |
| Kernel release | `5.4.302-moto-gc95c72eabbb8` |
| Root solution | SukiSU-Nova v3.0.0 (`builtin-new` @ `5a3ec414`) |
| Hiding solution | SUSFS v2.4.0 (non-GKI 5.4 port, SUSFS inline hooks) |
| Final artifact | `build/lineage-24.0-20261226-nightly-fogos-relock.zip` |

## 1. Important Warnings

- This project applies **only to the device, ROM version, and kernel commit listed above**. It is not a generic root solution and is not intended for other LineageOS nightlies or other devices.
- Unlocking or relocking the bootloader and flashing partitions will erase user data and carries a risk of bricking the device. All device-side operations are the sole responsibility of the device owner.
- The scripts in this project **never invoke `adb` or `fastboot`** and never flash a device automatically. Flashing, relocking, and recovery sideloading must be performed manually by the device owner.
- **You must generate and securely back up your own signing keys.** Never use keys, demo keys, or test keys provided by anyone else. Private keys and passphrases must not be uploaded to cloud storage, chat services, code hosting platforms, or any other third-party service.
- Losing `avb.key` or `ota.key` may make it impossible to sign or install future updates on a relocked device. Recovery generally requires unlocking the bootloader again and wiping data.
- Generating only the kernel `Image` or `boot-ksu.img` does not constitute a completed release. The final deliverable must be a complete signed OTA that passes `relock.sh verify` and outputs `OK!`.
- This is an unofficial project. It is not affiliated with Motorola, LineageOS, SukiSU, or SUSFS, and it comes with no warranty of any kind.

## 2. Update Procedure

### 2.1 Updating LineageOS

When a new official LineageOS full OTA is released, follow these steps:

1. Obtain the new official **full OTA** and record its filename and SHA-256. Do not use incremental packages.
2. Update the OTA version, filename, SHA-256, and stock boot checksum in `src/versions.lock`. If the kernel commit changes, also update the kernel commit, source archive, and vermagic.
3. If the kernel commit changes, reapply or port `src/kernel-patches/` on a clean tree of the new commit. Verify that the patches apply cleanly and function correctly, then update `src/susfs-patches/PROVENANCE.md`.
4. Rebuild and sign with the same `key/` directory:

   ```bash
   ./script/build.sh all
   ```

   Alternatively, run `./script/build.sh fetch`, `kernel`, `boot`, and `sign` individually.
5. Confirm that `relock.sh verify` outputs `OK!`.
6. On a relocked device, manually sideload the new self-signed full OTA from recovery. After the first boot, wait for the virtual A/B snapshot merge to finish. Do not downgrade, and do not sideload again or install modules that could cause a boot loop before the merge completes.
7. After relocking, the built-in system Updater cannot install unsigned official OTAs. Disable the LineageOS Updater on the device, for example:

   ```bash
   adb shell pm disable-user --user 0 org.lineageos.updater
   ```

> Every OTA release must be fully re-signed with the same key set. Never flash an unsigned boot image to a relocked device.

### 2.2 Updating SukiSU-Nova, SUSFS, and Toolchain Components

- **SukiSU-Nova**: SukiSU is built into the kernel. Changing its branch or commit requires rebuilding the kernel. If the manager APK matches the kernel signature, replacing only the manager APK normally does not require a kernel rebuild.
- **SUSFS**: Upgrading SUSFS requires re-porting or re-exporting `src/kernel-patches/`, updating `src/susfs-patches/PROVENANCE.md`, and completing a full build and signature verification.
- **Toolchain / clang / avbroot / packing tools**: Update the version, download URL, and SHA-256 in `src/versions.lock`, then rebuild. If the change affects kernel compilation, re-verify vermagic and module compatibility.
- **Key rotation**: Replacing `avb.key` or `ota.key` is equivalent to performing the initial key-swap procedure again. It requires unlocking, wiping data, re-enrolling the AVB public key, and relocking. A relocked device should continue using the same key set.

### 2.3 When a Kernel Rebuild Is Required

| Change | Kernel rebuild required |
|---|---|
| LineageOS update with a changed kernel commit | Yes |
| SukiSU-Nova branch or commit change | Yes |
| Any `CONFIG_KSU*` configuration change | Yes |
| SUSFS patch change | Yes |
| Manager APK replacement with the same signature | No |
| ROM, device, or toolchain change | Yes, with vermagic and signing re-verification |

## 3. Threat Model and Security Boundaries

- **Physical device security**: The target LineageOS build does not provide an OEM unlocking protection toggle, so anyone with physical access can unlock the bootloader and wipe data. Relocking the bootloader also does not prevent someone with physical access from wiping the device or clearing data from recovery. This project does not treat relocking as an anti-forensics or physical-access protection measure. Encrypt and back up important data offline.
- **Key security**: Signing private keys are the root of the entire AVB/OTA trust chain. Leaked private keys allow an attacker to sign images or OTAs that the device will accept. Store keys encrypted offline and restrict key directory permissions.
- **Flashing safety**: Relocking the bootloader after modifying only boot will break the signature chain, and the device may fail to boot. The complete AVB/OTA chain must be re-signed and pass `verify` before relocking.
- **Detection limits**: SUSFS significantly reduces exposure at the path, mount, stat, maps, and symbol levels, but this is **not an invisible root**. Kernel configuration in `/proc/config.gz`, build information in `/proc/version`, and TEE-backed Play Integrity verdicts cannot be fully hidden at the kernel level.
- **OTA integrity**: Only use the pinned version's full OTA and verified pinned inputs. Every download is checked against the SHA-256 or fixed commit in `src/versions.lock`. Do not bypass verification or use images from untrusted sources.
- **Third-party components**: Kernel patches, SukiSU-Nova, SUSFS, clang, avbroot, Magisk, payload-dumper-go, and other components come from third-party projects. Their licenses and security responsibilities remain with their respective projects and users.

## 4. Project Layout

```text
release/
├── README.md                  # Project documentation
├── mirrors.conf               # Download mirror configuration
├── script/
│   ├── build.sh               # Build, repack, and re-sign entry point
│   ├── clean.sh               # Build directory cleanup
│   └── relock.sh              # Host-side AVB/OTA key, re-sign, and verify helper
├── src/
│   ├── Containerfile          # Ubuntu 24.04 build environment
│   ├── fogos.config           # Device kernel configuration baseline
│   ├── versions.lock          # Pinned input versions, commits, and SHA-256 values
│   ├── susfs-patches/         # SUSFS port patches and provenance
│   └── kernel-patches/        # Fixed kernel patch series 0001..0003
├── key/                       # Local signing keys (never commit or distribute)
└── build/                     # Caches, tools, logs, and artifacts (generated)
    ├── cache/                 # Download cache
    ├── tools/                 # payload-dumper-go, magiskboot, avbroot
    ├── out/                   # Kernel build output
    ├── boot-stock.img         # Stock boot extracted from the OTA
    ├── boot-ksu.img           # Boot with replaced kernel (intermediate)
    └── lineage-24.0-20261226-nightly-fogos-relock.zip  # Final signed OTA
```

### Pinned Inputs Summary

All pinned versions and checksums are defined in `src/versions.lock`. Key inputs include:

| Component | Pinned value |
|---|---|
| LineageOS OTA | `24.0-20261226-NIGHTLY-fogos` full package |
| Kernel source | LineageOS `android_kernel_motorola_sm6375` @ `c95c72eabbb8` |
| SukiSU-Nova | `builtin-new` @ `5a3ec4145059ed2c4f22c70a16a28a616e104c33` |
| SUSFS | v2.4.0 (non-GKI 5.4 port) |
| Clang | AOSP prebuilt `clang-r596125` |
| Build base image | Ubuntu Base 24.04.5 rootfs |
| payload-dumper-go | 2.1.0 |
| Magisk / magiskboot | v31.1 |
| avbroot | 3.41.1 |

### Kernel Patch Series

`src/kernel-patches/` contains three fixed patches applied in order by `build.sh fetch`:

| Patch | Purpose |
|---|---|
| `0001-baseline-KSU-builtin-new-openssl4-fix.patch` | SukiSU `builtin-new` wiring and OpenSSL ENGINE compatibility |
| `0002-local-integrate-SUSFS-v2.4.0-non-GKI-5.4-port-SukiSU.patch` | SUSFS v2.4.0 non-GKI 5.4 port and inline hooks |
| `0003-local-kallsyms-hide-ksu_-susfs_-symbols-by-substring.patch` | Substring fallback for hiding `ksu_*` / `susfs_*` kallsyms symbols |

## 5. Setting Up the Build Environment

### 5.1 System Requirements

- x86_64 Linux host, preferably Ubuntu 24.04 / 26.04 or Debian.
- **podman** for container-based builds; Docker Hub is not required.
- At least approximately 15 GB of free disk space.
- Kernel headers and cross-compilation toolchains are not required on the host; build dependencies are installed inside the container by `src/Containerfile`.

### 5.2 Installing Host Dependencies

The scripts only check for and invoke tools; they never install host packages automatically.

Ubuntu / Debian:

```bash
sudo apt-get update
sudo apt-get install -y \
  podman git curl tar gzip ca-certificates unzip \
  uidmap slirp4netns fuse-overlayfs
```

Fedora:

```bash
sudo dnf install -y podman git curl tar gzip ca-certificates unzip \
  shadow-utils slirp4netns fuse-overlayfs
```

Arch Linux:

```bash
sudo pacman -S --needed podman git curl tar gzip ca-certificates unzip \
  shadow slirp4netns fuse-overlayfs
```

On other distributions, install equivalents of `podman`, `git`, `curl`, `tar`, `gzip`, `unzip` (or `python3`), `sha256sum` (coreutils), and the rootless podman helpers `uidmap` / `newuidmap` and `slirp4netns`.

Verify podman as your normal user. Do not run project scripts with `sudo`:

```bash
podman --version
podman info >/dev/null && echo "podman OK"
```

If `podman info` reports permission or user-namespace errors, `uidmap` or `slirp4netns` is usually missing. Install them and log in again.

`adb` / `fastboot` (Android platform-tools 35 or newer) and appropriate udev rules are needed only for device-side operations. On Ubuntu, install `android-sdk-platform-tools` and `android-sdk-platform-tools-common` when available, or add the official platform-tools directory to `PATH`.

## 6. Obtaining the Project

Clone the repository:

```bash
git clone <REPOSITORY_URL> fogos-release
cd fogos-release
```

If the project is distributed as a source archive, extract it and enter the project root directory. Ensure the scripts are executable:

```bash
chmod +x script/*.sh
```

`key/` and `build/` are local private or generated directories and must not be committed to a repository, included in release archives, or uploaded to public locations.

## 7. Configuring Mirrors and Building

### 7.1 Configuring Download Mirrors

Edit `mirrors.conf` according to your network environment. You may comment out or leave a mirror entry empty to fall back to the official upstream. Regardless of the mirror used, every download is still verified against the SHA-256 or fixed commit in `src/versions.lock`.

```bash
${EDITOR:-vi} mirrors.conf
./script/build.sh doctor
```

`doctor` is read-only. `[missing]` indicates a required host tool is absent; `[--]` indicates an input has not yet been downloaded or generated and will be fetched automatically in a later step; it is not an error.

### 7.2 First Build

```bash
# 1. First-time setup: check host tools, fetch pinned inputs, and build the compile image
./script/build.sh bootstrap

# 2. Generate signing keys (skip if keys already exist; never overwrite existing keys)
if [ ! -f key/avb.key ]; then
  ./script/relock.sh keys ./key
fi

# 3. Compile the kernel, repack boot, re-sign, and verify the full OTA
./script/build.sh all
```

Expected outputs:

- Kernel image: `build/out/arch/arm64/boot/Image`
- Stock boot: `build/boot-stock.img`
- Boot with replaced kernel: `build/boot-ksu.img` (intermediate)
- Final signed OTA: `build/lineage-24.0-20261226-nightly-fogos-relock.zip`
- Logs: `build/build.podman.log`, `build/boot.log`

The build automatically verifies:

- `kernelrelease` is `5.4.302-moto-gc95c72eabbb8`
- The build log contains `SUSFS_VERSION: v2.4.0` and `using SUSFS_INLINE_HOOK`
- Only the kernel is replaced in the new boot; the ramdisk matches stock
- The final OTA passes `relock.sh verify` and outputs `OK!`

### 7.3 Reusing an Existing Official OTA

If you already have the exact matching official full OTA, specify `FOGOS_OTA_ZIP` to reuse it. Its SHA-256 is still verified:

```bash
FOGOS_OTA_ZIP=/path/to/lineage-24.0-20261226-nightly-fogos-signed.zip \
  ./script/build.sh all
```

### 7.4 Manual Verification

```bash
# Kernel release string
cat build/out/include/config/kernel.release
# Expected: 5.4.302-moto-gc95c72eabbb8

# SUSFS / SukiSU markers
grep -E 'SUSFS_VERSION|using SUSFS_INLINE_HOOK|SukiSU-Nova version' \
  build/build.podman.log | sort -u

# Verify the final signed OTA (the last line must be OK!)
./script/relock.sh verify \
  build/lineage-24.0-20261226-nightly-fogos-relock.zip \
  key
```

## 8. Script Reference

### 8.1 `script/build.sh`

Downloads pinned inputs, builds the container image, compiles the kernel offline, repacks boot, re-signs the OTA, and verifies it.

```text
build.sh doctor      Check host tools and build step status (read-only)
build.sh fetch       Download and verify all pinned inputs and apply patches under src/
build.sh image       Import Ubuntu Base rootfs and build the compile image
build.sh bootstrap   doctor + fetch + image (first-time setup)
build.sh kernel      Compile the kernel in an offline container (--network=none)
build.sh boot        Extract stock boot from the OTA, replace the kernel, and repack
build.sh sign        Re-sign the full OTA with key/ and verify it automatically
build.sh all         fetch + image + kernel + boot + sign
```

Typical step-by-step usage:

```bash
./script/build.sh doctor
./script/build.sh fetch
./script/build.sh image
./script/build.sh kernel
./script/build.sh boot
./script/build.sh sign
```

Common environment variables:

| Variable | Default | Description |
|---|---|---|
| `FOGOS_SRC_ROOT` | `build/src` | Source directory |
| `FOGOS_BUILD_DIR` | `build/` | Build directory |
| `FOGOS_KEY_DIR` | `key/` | Signing key directory |
| `FOGOS_BUILD_IMAGE` | `localhost/fogos-build:24.04.5` | Local compile image |
| `FOGOS_BASE_IMAGE` | `localhost/ubuntu-base:24.04.5` | Base image |
| `FOGOS_OTA_ZIP` | unset | Reuse an existing matching full OTA |
| `FOGOS_MIRROR_CONF` | `mirrors.conf` | Mirror configuration file |
| `FOGOS_GITHUB_MIRROR` | see `mirrors.conf` | Override the GitHub mirror |
| `FOGOS_LINEAGEOS_MIRROR` | see `mirrors.conf` | Override the LineageOS OTA mirror |
| `FOGOS_CLANG_MIRROR` | see `mirrors.conf` | Override the AOSP clang mirror |
| `FOGOS_UBUNTU_BASE_MIRROR` | see `mirrors.conf` | Override the Ubuntu Base mirror |
| `FOGOS_NET_RETRIES` | `3` | Network retry count |
| `FOGOS_NET_RETRY_DELAY` | `3` | Retry delay in seconds |
| `JOBS` | `nproc` | Parallel build jobs |

Build image notes:

- The base rootfs comes from Ubuntu's official `ubuntu-base-24.04.5-base-amd64.tar.gz`. After SHA-256 verification, it is imported via `podman import` as `localhost/ubuntu-base:24.04.5`.
- `src/Containerfile` installs build dependencies on top of it to produce `localhost/fogos-build:24.04.5`.
- Kernel compilation runs with `--network=none` and performs no network access.

### 8.2 `script/clean.sh`

Cleans known contents of the build directory. **No mode ever deletes, moves, or overwrites `key/` or `FOGOS_KEY_DIR`.**

```text
clean.sh [options]

--all         Default. Remove all known build contents (outputs, cache, tools, sources); keep unknown entries
--artifacts   Remove build outputs and logs only
--cache       Remove known download caches (keep unknown files)
--tools       Remove installed known tools (keep unknown files)
--src         Remove the downloaded source tree build/src
--purge       Remove everything under build/, including unknown or manually placed entries
--dry-run     Show what would be removed/kept and its size; delete nothing
-y, --yes     Skip confirmation prompt
-h, --help    Show help
```

Common operations:

```bash
./script/clean.sh --dry-run               # Preview
./script/clean.sh --artifacts --yes       # Clean outputs and logs only
./script/clean.sh --all --yes             # Clean all known build contents
./script/clean.sh --purge --yes           # Wipe the entire build/ directory
```

`--all` removes cached pinned OTA files, tool archives, and other downloads. Use `--artifacts` if you want to keep caches and tools. The default mode preserves and lists unknown files.

### 8.3 `script/relock.sh`

Host-side AVB/OTA re-signing helper. It never invokes `adb` or `fastboot`.

```text
relock.sh keys    <keys-dir>
relock.sh patch   <orig-ota.zip> <boot-ksu.img> <keys-dir> <out-patched.zip>
relock.sh verify  <ota.zip> <keys-dir>
relock.sh extract <ota.zip> <out-dir>
relock.sh demo
```

#### Generating Keys

```bash
./script/relock.sh keys ./key
```

Generated key files:

| File | Purpose | Public? |
|---|---|---|
| `avb.key` | AVB signing private key | **No, back up offline** |
| `avb_pkmd.bin` | AVB public key enrolled in the bootloader | Yes |
| `ota.key` | OTA / payload signing private key | **No, back up offline** |
| `ota.crt` | OTA certificate written into `otacerts.zip` | Yes |
| `avb.pass` / `ota.pass` | Optional local passphrase files | **No** |

Passphrase source priority:

1. `AVB_PASS` / `OTA_PASS` environment variables (intended for demos or automation only);
2. Passphrase files specified by `AVB_PASS_FILE` / `OTA_PASS_FILE`;
3. `avb.pass` / `ota.pass` in the keys directory;
4. If none are provided, `avbroot` prompts interactively.

The `keys` command never overwrites existing keys; it exits if `avb.key` or `ota.key` already exists.

#### Re-signing the Full OTA

```bash
./script/relock.sh patch \
  build/cache/lineage-24.0-20261226-nightly-fogos-signed.zip \
  build/boot-ksu.img \
  ./key \
  build/lineage-24.0-20261226-nightly-fogos-relock.zip
```

`patch` refuses to overwrite an existing output file. `build.sh sign` writes to a temporary file first and atomically replaces the final artifact after verification succeeds.

#### Verifying the OTA

```bash
./script/relock.sh verify \
  build/lineage-24.0-20261226-nightly-fogos-relock.zip \
  ./key
```

Verification covers the whole-file signature, payload signature, partition hashes, AVB signatures, and `otacerts.zip` in the recovery ramdisk. The last line must be `OK!`.

#### Extracting Fastboot Images

```bash
./script/relock.sh extract \
  build/lineage-24.0-20261226-nightly-fogos-relock.zip \
  ./fastboot-images
```

Produces `boot.img`, `system.img`, `vbmeta.img`, `vbmeta_system.img`, `vendor_boot.img`, and related images.

#### Offline Demo

`relock.sh demo` is intended only for offline re-signing demonstrations in a development environment and requires corresponding demo OTA and boot images plus one-time demo keys. **Demo keys and demo artifacts must never be flashed to a real device.**

## Appendix C: Device Flashing and Relocking

> The following operations are provided as procedural guidance only and are never executed automatically by project scripts. Before proceeding, make sure you understand the risks, have backed up your keys offline, and have obtained `OK!` from `relock.sh verify`.

### C.1 Preparation

- An unlocked device and working `adb` / `fastboot`.
- A complete OTA signed with your own keys and verified successfully.
- Confirmation of the device's current slot and logical partition layout; do not assume all partitions or slots exist.

### C.2 Keys and Signature Chain

- The `avb_custom_key` enrolled in the bootloader must match `avb_pkmd.bin`, generated from the `avb.key` used for signing.
- The OTA's `otacerts.zip` contains `ota.crt`; future updates must continue using the same `ota.key` / `ota.crt`.
- Modifying only `boot` without re-signing the full AVB chain (`vbmeta`, `vbmeta_system`, etc.) will prevent the device from booting after relocking.

### C.3 Extracting Fastboot Images

```bash
./script/relock.sh extract \
  build/lineage-24.0-20261226-nightly-fogos-relock.zip \
  ./fastboot-images
```

### C.4 Initial Flashing and Relocking Steps

1. With the bootloader unlocked, flash `boot`, `vbmeta`, `vbmeta_system`, `vendor_boot`, and `system` according to the device's actual partition layout. You can use `fastboot --slot all flash <partition> <image>` where applicable. Logical partitions such as `system` should be written in `fastbootd` according to the actual slot layout.
2. Enroll your AVB public key:

   ```bash
   fastboot erase avb_custom_key
   fastboot flash avb_custom_key ./key/avb_pkmd.bin
   ```

3. Reboot into the system and confirm that the ROM version, kernel version, and root functionality are correct.
4. Reboot into recovery and manually sideload the signed full OTA:

   ```bash
   adb reboot sideload
   adb sideload build/lineage-24.0-20261226-nightly-fogos-relock.zip
   ```

5. After confirming the system boots normally and touch, Wi-Fi, and other functions work, relock the bootloader (**this wipes data**):

   ```bash
   adb reboot bootloader
   fastboot flashing lock
   ```

> If any verification step fails, stop and do not relock. After relocking, never flash unsigned images or images with a mismatched signature chain.

### C.5 Updates After Relocking

- Re-sign a new official full OTA using the same `key/` and verify it successfully.
- Boot into recovery and sideload manually, then wait for the virtual A/B snapshot merge to complete.
- Do not downgrade, and do not sideload again or install high-risk modules before the merge completes.
- Keep the LineageOS system Updater disabled, or ensure that only self-signed OTAs are installed.

### C.6 Recovery If the Device Fails to Boot After Relocking

If the device fails to boot after relocking because boot was not signed correctly or the signature chain does not match, the usual recovery is to unlock the device again, wipe data, and repeat the initial key-swap procedure. Never replace the boot partition through a manager app on a relocked device.

## License

- Kernel-derived files (`src/kernel-patches/`, `src/susfs-patches/*.patch`, and `src/fogos.config`) are licensed under **GPL-2.0-only**; see `LICENSES/GPL-2.0-only.txt`.
- All other project files are licensed under **ISC**; see `LICENSE`.
- Third-party components remain under their respective licenses.

## Acknowledgements

This project uses the following open-source projects and infrastructure. Thanks to their authors and maintainers:

- [LineageOS](https://lineageos.org/) and the `android_kernel_motorola_sm6375` kernel source
- [SukiSU-Nova](https://github.com/SukiSU-Nova/SukiSU-Nova) and [KernelSU](https://github.com/tiann/KernelSU)
- [SUSFS](https://gitlab.com/simonpunk/susfs4ksu) and the non-GKI 5.4 port by [JackA1ltman/NonGKI_Kernel_Build_2nd](https://github.com/JackA1ltman/NonGKI_Kernel_Build_2nd)
- [AOSP prebuilt clang](https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86)
- [avbroot](https://github.com/chenxiaolong/avbroot)
- [Magisk](https://github.com/topjohnwu/Magisk) (`magiskboot`)
- [payload-dumper-go](https://github.com/ssut/payload-dumper-go)
- [Ubuntu Base](https://cdimage.ubuntu.com/ubuntu-base/) and the podman build environment
- Public mirror services used for download access

Provenance for non-official changes in this project is recorded in `src/susfs-patches/PROVENANCE.md`.
