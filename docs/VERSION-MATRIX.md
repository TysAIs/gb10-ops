# Version matrix: what is qualified, applied, and forbidden

One row per component of the GB10 node standard. This file is the
version record for the reference four-node cluster the repo is
maintained against (two NVIDIA DGX Spark units, two Acer Veriton
GB10 units, one TP4 serving ring); the standard itself is for any
GB10 device, any node count.

Reading the states:

- **Qualified**: accepted as the standard after evaluation.
- **Applied, verified (date)**: running on the reference cluster and
  read back on that date. This repo records only applied and
  verified state; a version nobody has run is never written as
  applied.
- **Pending verification**: staged or in qualification. It becomes
  applied only when the `docs/UPDATE-CYCLE.md` checklist passes on
  the nodes, with that date.
- **Forbidden**: never install or boot. Not a preference; each entry
  carries its reason.

Node differences are recorded as generations (NVIDIA unit / Acer
unit), never as hostnames. Firmware is one-way: there is no firmware
rollback on this platform, so the rollback column for firmware rows
is the compensating control (pre-update snapshot, canary order).

| Component | Qualified | Applied on the reference cluster | Rollback | Forbidden / notes |
|---|---|---|---|---|
| DGX OS | 7.6.0 | 7.6.0, verified 2026-12-05 (all four nodes) | Previous OTA state per NVIDIA path | DGX OS 8 is not released for Spark; a reflash buys nothing over the in-place path |
| Ubuntu base | 24.04 LTS | 24.04.5, verified 2026-12-05 (three nodes); one node at 24.04.4, alignment pending verification | n/a | Point-release drift across a cluster is a defect to close, not a variant |
| Kernel | 7.0.0-1027-nvidia-64k (64 KiB pages) | 7.0.0-1027-nvidia-64k, verified 2026-12-05 (all four nodes); landed with `nvidia-spark-initcall-bl` 1.0-2 in the same update set | Heavier than a re-pin: reinstall the 1019 NVIDIA module packages and the 580.178.04 driver suite from the archive, then re-pin GRUB to the 1019-64k entry (`docs/UPDATE-CYCLE.md` section 7). The 1019 and 6.17.0-1032 images stay installed and bootable, without GPU modules until the packages are restored | **7.0.0-1024 in any form**: idle resets, freezes, bootloops, no qualification. Never mix kernels or page sizes across a cluster. Recorded 2026-12-05: the non-64k 7.0.0-1024 image package is present on one node from an earlier state; it has never booted, has never been the boot default, and is not the qualified flavor; the ban in this cell stands for the qualified 64k flavor |
| Kernel 7.0.0-1025 | The CVE-2026-98432 fix kernel when the Dec 2026 cycle was planned | **Never installed; superseded before landing.** The HWE meta target had moved to 1027, the cumulative rollup on the same series, which carries the 1025 fix; the cycle landed 1027 instead (verified 2026-12-05) | n/a | The fix's presence in 1027 rests on Ubuntu's cumulative-series property (security fixes are never dropped within a series). The per-image changelogs on the nodes carry no CVE text, so there is no local changelog line to cite; recorded here so nobody quotes the fix as changelog-verified |
| GPU driver | 580.196.07 | 580.196.07, verified 2026-12-05 (all four nodes) | With the kernel rollback: the 580.178.04 suite stays in the archive and is reinstalled with the 1019 module packages | Plain `apt upgrade` as the update path (torn driver/firmware pairing). Kernel and driver are one paired stack: every post-1019 kernel's module package pins `nvidia-kernel-common-580` to exactly 580.196.07, and the 1019 modules pin exactly 580.178.04, so the two generations cannot coexist on one node; a kernel move forces the driver move |
| CUDA (host) | 13.0 | 13.0, verified 2026-12-05 | With the driver, official path only | Container userspace versions are the serving recipe's record, not this matrix |
| BIOS / UEFI | Per generation | NVIDIA units: 0ACUM028; Acer units: 0ACUM08; verified 2026-12-05 | None (firmware is one-way); pre-update snapshot is the control | The Acer generation is one revision behind; alignment via fwupd is a future-cycle item, pending verification (fwupd was out of scope for the Dec 2026 cycle) |
| EC firmware | Per generation | NVIDIA units: 3.13.7; Acer units: 3.5.8; verified 2026-12-05 | None (firmware is one-way) | Known issues by generation: 3.13.7 carries an ACPI fan-control regression report (fans hold ~2,500 RPM, ACPI writes ignored); both generations are exposed to the EC mailbox latch (`docs/UPDATE-CYCLE.md` section 5). Downgrading EC to chase the fan report is unofficial and not part of this standard |
| SoC firmware | 2.158.15 (NVIDIA 7.6.0 table) | Per NVIDIA's 7.6.0 component table; per-node readback pending verification | None (firmware is one-way) | Recorded from the vendor table, not yet read back per node; do not cite as node-verified |
| USB-C PD controller firmware | 0x00000519 (Founders Edition track) | Verified 2026-11 (first-boot checklist); not re-verified 2026-12-05 | None (firmware is one-way) | Factory stub 0x00000001 is a silent fwupd failure state, not a version; see README first-boot checklist. Some units expose no PD entry to fwupd at all. PD firmware tracks are vendor-specific and do not interchange (the ASUS track carries different version numbers); flash only the node's own vendor track (`docs/POWER-DELIVERY.md`) |
| ConnectX-7 firmware | Per generation | NVIDIA units: 28.50.1002; Acer units: 28.45.4028; verified 2026-12-05 | None (firmware is one-way) | `doca-ofed` and `kernel-mft-dkms` are forbidden with any CX-7 firmware (they shadow the inbox mlx5 driver) |
| Display carveout daemon (optional, gated) | spark-attic atticd on a node-validated driver (`docs/DISPLAY-CARVEOUT.md`) | Installed 2026-11-16 on all four nodes, validated then on driver 580.178.04 / kernel 7.0.0-1019-nvidia-64k, `lent_mib 0`. **Not revalidated after the Dec 2026 stack move**: on kernel 1027 / driver 580.196.07 the gate blocks (shim shipped, not node-validated), so the daemon lends nothing | Revalidation is upstream's `attic-update.sh` on a node; not done in the Dec 2026 cycle | Never a second carveout lender on the same node; UEFI Display Reserved Memory set to Auto is mutually exclusive with lending |
| Serving recipe | spark-ds41f 1126 (Christopher Owen) | 1126, verified 2026-12-05 (serving on all four nodes, one TP4 ring) | Previous recipe release per the recipe's own procedure | Recorded here as a version fact only; recipe internals are the recipe's own documentation. Requires DGX OS 7.6.0 stack or later |
| Time sync | chrony, `rtcsync` disabled (layer 1); RTC devices removed on the kernel command line (layer 2) | **Both layers applied and verified 2026-12-05 (all four nodes)**: chrony active, `rtcsync` commented out, `STA_UNSYNC=True` read back per node, no node latched before or after; `zz-no-hardware-clock.cfg` present, `/dev/rtc*` absent after reboot, both blacklists live in `/proc/cmdline` | Layer 1: restore the `rtcsync` line (re-arms the latch; not recommended). Layer 2: remove the grub.d file, `update-grub`, reboot | systemd-timesyncd as the time daemon on a GB10 node: its first-sync report is the latch trigger (`docs/UPDATE-CYCLE.md` section 5). Skip layer 2 where a node has no NTP route |
| GRUB boot default | Explicit target-kernel entry | 7.0.0-1027-nvidia-64k entry, verified 2026-12-05: all four nodes boot 1027, and the generated grub.cfg default was read back against the 1027-64k entry before each reboot in the cycle. The entry is named by the grub.d trial drop-in (`zz-spark-kernel-trial.cfg`), which overrides the `GRUB_DEFAULT` string in `/etc/default/grub`; that file still names the 6.17.0-1032 entry, and the drop-in sorts later and wins | Re-pin to the rollback kernel's explicit entry (after the package restore in the kernel row) | `GRUB_DEFAULT=saved` in any form (`docs/HARDENING.md`) |

## Reading NVIDIA's tables (Dec 2026 survey)

NVIDIA publishes two version tables and they disagree. The
Spark-specific release notes are authoritative for Founders Edition
units (DGX OS 7.6.0, driver 580.178.04, kernel 7.0.0-1019, EC
3.13.7, SoC 2.158.15); the generic DGX OS 7 guide's 7.6.0 table
lists the Spark at driver 580.173.02 and kernel 7.0.0-1018. Do not
merge the two tables. OEM GB10 units update on their vendor's
cadence, not the Founders Edition one; this matrix records each
generation separately for that reason. Bridge rule from the vendor:
a node on DGX OS 7.5.0 or older must take 7.6.0 before any DGX OS 8
move, and DGX OS 8 does not list the Spark as supported at the time
of writing.

## How this matrix changes

A row changes in the same commit series as the work it records, and
only after the verification evidence exists: the update cycle's
checklist output and the before/after inference pair. A row that
cannot be re-verified at a later pass is marked as such, with the
date it was last verified, rather than silently carried as current.
