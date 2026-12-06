# Recovery: when a GB10 node is down, wedged, or suspect

Recovery has tiers. Use the least destructive one that fits, and
prove the node healthy afterwards with `deploy/health-check.sh`
before it serves again.

## Tier 0: wedged, not dead

Two distinct wedges park a GB10 GPU near 611 MHz with no throttle
reason shown. They have different cures, so tell them apart first:

- **EC latch**: hardware clock frozen, fans at 0. Cure: shutdown,
  AC out 1 to 5 minutes, power on, then the time-sync fix.
  Full procedure: `docs/UPDATE-CYCLE.md` section 5.
- **PD wedge**: hardware clock advancing. Cure: drain the power
  brick, not just the node. Differential and procedure:
  `docs/POWER-DELIVERY.md`.

A hard power-off from the power-delivery defect needs AC unplugged
30 to 60 seconds; a reboot does not fix it
(`docs/POWER-DELIVERY.md`).

## Tier 1: back up the standard's own configuration

The node standard lives in a small set of files. Back them up
before any update cycle and after any deliberate change, so a
rebuild or a repair restores the standard, not a guess:

```bash
sudo tar czf gb10-node-config-$(hostname)-$(date +%F).tar.gz \
  /etc/default/grub /etc/default/grub.d \
  /etc/netplan /etc/sysctl.d/99-gb10-hardening.conf \
  /etc/nftables.conf /etc/nftables.d /etc/chrony/chrony.conf \
  /etc/systemd/system/gb10-clock-cap.service \
  /etc/systemd/system/gb10-cpu-cap.service
```

Restore is the reverse: unpack, `update-grub`, `sysctl --system`,
reload the firewall table, and run `deploy/health-check.sh` until
it passes. Model weights and serving data are the serving recipe's
backup problem, not this repo's; the community pattern is one
shared copy on NFS rather than a copy per node, which also removes
most of what a per-node backup would carry.

## Tier 2: NVIDIA System Repair (non-destructive)

NVIDIA's recovery tooling has two tiers and the order matters.
**System Repair** repairs an installed system and can back up files
without erasing the SSD. Try it before Recovery. (NVIDIA DGX Spark
System Recovery guide; the Repair path is linked from it.)

## Tier 3: NVIDIA System Recovery (factory restore, erases the SSD)

Founders Edition: the FE operating system is **not an ISO**; the
recovery media is a tar.gz archive from NVIDIA, written to a USB
drive of at least 16 GB with the supplied CreateUSBKey script, and
run with keyboard and display attached: UEFI Restore Defaults,
Secure Boot factory keys, Boot Override to the USB, START RECOVERY.
It erases the internal SSD. If the SSD is TCG password-locked and
the password is lost, the drive must be reset before re-imaging
(NVIDIA's "Reset a Locked NVMe SSD" procedure, linked from the
Recovery guide). After a restore, the node is a blank DGX OS
install: re-apply this standard from the README first-boot
checklist, restore the Tier 1 backup, and verify.

OEM GB10 units (Acer and others) do not use the Founders Edition
recovery media; their restore path is the OEM's. Record which path
each generation in your fleet uses in `docs/VERSION-MATRIX.md`
before you need it at 2 a.m.

## The RMA gate: NVIDIA Field Diagnostic

Before blaming software for a hardware-shaped failure, and before
an RMA, run NVIDIA's Field Diagnostic (`dgx-spark-fieldiag`,
`partnerdiag --field`). It tests the system end to end and writes a
log bundle with a `summary.json` built for RMA intake; verdicts are
PASS, FAIL, or RETEST. Two cautions: the run wants Secure Boot
disabled for the test and re-enabled after, and the widely linked
custhelp runbook for it is old (flagged stale in this repo's Dec
2026 survey); confirm the current procedure on NVIDIA's DGX Spark
Support page before a run. A unit that fails PowerStress at stock
configuration in a cool room is an RMA conversation, not a tuning
problem.
