<!-- SPDX-License-Identifier: ISC -->
# SUSFS patch provenance and anchors

> For the complete integration record, per-file source annotations (three levels [U]/[C]/[M]),
> rewrite rationale, and reproduction steps, see `~/fogos/README.md` **Appendix B**.
> This file keeps only the most important anchors for quick verification.

## Source anchors (2026-12-18)

| Source | Anchor | Nature |
|---|---|---|
| `susfs_patch_to_5.4.patch` | <https://github.com/JackA1ltman/NonGKI_Kernel_Build_2nd> `mainline` @ `9cf4a5cf8598f4ed0cb4ecf3513702eaf0d32a4b` (2026-12-13), `Patches/Patch/` | [C] Community non-GKI 5.4 port, SUSFS v2.4.0 snapshot |
| hook/selinux porting reference | <https://gitlab.com/simonpunk/susfs4ksu> `gki-android12-5.10` @ `3fae6ad608156a8bd3b354151283026349f7da08` (2026-12-17), `50_add_susfs_in_gki-android12-5.10.patch` | [U] Official GKI patch, used as reference only, not applied directly |
| Compatibility baseline | susfs4ksu `gki-android14-6.1` @ `3861d6ae36403d6bcc89187aaf81e6670e76a8e0` (2026-12-17), `susfs.h`/`susfs.c`/`susfs_def.h` | [U] Used for comparison; its `susfs.h` is byte-for-byte identical to the one above |
| SukiSU-Nova | `builtin-new` @ `5a3ec414` | [U] Includes all KSU-side susfs integration; **do not** apply the official `10_enable_susfs_for_ksu.patch` again |

## Official 5.4 support status (why the combination above is needed)

The official `kernel-5.4` branch has been frozen at SUSFS v1.5.5 since 2025-02 and lacks
v2.x symbols such as `susfs_set_current_proc_umounted` and
`susfs_add_sus_avd_allowed_by_type`; building with SukiSU-Nova v3.0.0 will fail. Active
development only happens on the gki-* branches (v2.4.0, written for 5.10+ kernels).
Therefore: use the [C] 5.4 adaptation snapshot for the core, and manually port the
hook/selinux parts from the latest official diff ([M], see Appendix B.2/B.3 for annotations).

## Kernel-side change replay

The changes on the current baseline `c95c72eabbb8` are pinned in `release/src/kernel-patches/0001..0003`
(originally exported as local commits on the 20261219 tree; the same fixed series applies cleanly to the 20261226 baseline):

- `0001`: SukiSU `builtin-new` wiring + `OPENSSL_ENGINE_STUBS` compatibility (commit `4af8968f1`);
- `0002`: SUSFS v2.4.0 non-GKI 5.4 port + SukiSU inline hooks (commit `9f6afc510`);
- `0003`: kallsyms fallback hiding `ksu_*`/`susfs_*` symbols by substring (commit `4da039c38`).

`build.sh fetch` applies these patches in order on a clean tree at the pinned baseline;
after a kernel upgrade, replay the same fixed series as above. If conflicts occur, resolve
them manually per Appendix B.2/B.3 of the main document and re-export the patches.
