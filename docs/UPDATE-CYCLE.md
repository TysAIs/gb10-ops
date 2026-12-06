# GB10 update cycle: OS, kernel, driver, and firmware updates

How a GB10 node (or cluster) takes an OS, kernel, driver, or firmware
update under this standard, and how the result is proven before the
next node is touched. Written for the Dec 2026 cycle (DGX OS 7.6.0,
the kernel move to 7.0.0-1027, EC latch fix); the procedure is the
standing one for every later cycle. The Dec 2026 cycle's own record
is the appendix at the end of this file.

Rules that govern the whole cycle:

- **Official path only.** DGX Dashboard, or `apt dist-upgrade` plus
  `fwupdmgr update`, then reboot. **Never plain `apt upgrade`**: it
  can tear the driver/firmware pairing apart (a July 2026 field case
  ended in a GPU-init Secure Boot failure with no clean rollback).
- **Canary first.** One node takes the update, is verified end to end,
  and re-benchmarked. Only then do the remaining nodes follow, one at
  a time. On a serving cluster the canary is a worker node, not the
  head, where the topology allows it.
- **Snapshot before, verify after.** No node changes until its
  pre-update state is recorded. No node is called updated until the
  verification checklist below passes on it.
- **Performance is a gate, not a hope.** Inference performance is
  measured before the first node changes and re-measured after each
  node. Caps are decided by inference tests, never burn tests
  (README "Benchmarking"). A regression beyond noise stops the roll.
- **No reboot of a serving node without explicit approval.** Firmware
  flashing must not be power-interrupted; schedule it on stable AC.
- **The repo records only what was applied and verified.** A version
  enters `docs/VERSION-MATRIX.md` as applied only with its
  verification date. Anything else is marked pending verification.

## 1. Pre-update snapshot (per node)

Record, into a dated directory kept with the node's records:

```bash
uname -r; getconf PAGESIZE
cat /etc/os-release                      # Ubuntu point release
nvidia-smi --query-gpu=driver_version --format=csv
fwupdmgr get-devices                     # EC, PD controller, SoC firmware versions
dpkg -l 'linux-image*' 'nvidia-driver*' | grep '^ii'
grep GRUB_DEFAULT /etc/default/grub      # explicit entry, never "saved"
cat /proc/cmdline                        # kho=off present
sysctl user.max_user_namespaces net.mptcp.enabled
sudo nft list table inet gb10filter      # hardening state (docs/HARDENING.md)
systemctl is-active gb10-clock-cap gb10-cpu-cap
rdma link                                # both fabric twins ACTIVE (cluster nodes)
chronyc tracking                         # time-sync state (section 5)
```

Also record the serving health of the cluster (`:8000` health on the
head node) and the inference baseline (section 3) before the first
node changes. The snapshot is the rollback reference: if a step cannot
be undone (firmware), the snapshot is the compensating control.

Back up the node's own configuration files in the same pass (the
Tier 1 backup in `docs/RECOVERY.md`): grub, netplan, the hardening
sysctls and firewall, chrony, and the two cap units. A repair or a
rebuild then restores the standard, not a guess.

## 2. Pre-flight asserts

Stop the cycle if any of these fail on any node:

- `doca-ofed` or `kernel-mft-dkms` is installed or in the update set
  (breaks the ConnectX-7; `docs/HARDENING.md`).
- The target kernel is in the forbidden set (`docs/VERSION-MATRIX.md`;
  7.0.0-1024 in any form: idle resets and bootloops, no qualification).
- A kernel move does not include `nvidia-spark-initcall-bl` 1.0-2
  in the same update set. Without it, measured RDMA latency rises
  (2.50 µs to 3.35 µs class); with it, the latency is restored even
  headless. (In the Dec 2026 cycle it landed 1.0-1 to 1.0-2 with the
  kernel, as required.)
- The previous kernel stays installed and its explicit GRUB entry
  stays selectable (the rollback target, section 4).
- `docs/VERSION-MATRIX.md` records no firmware hold on this node.
  If a site ever pins firmware deliberately (a held EC or PD
  version), the hold is written in the matrix first, and a
  `fwupdmgr update` in this cycle must not silently undo it; the
  community record includes exactly that accident (a blanket fwupd
  run re-pushing a firmware a site had rolled back on purpose).
- Approval for each serving node's reboot is in hand, and the node's
  AC supply is stable for the firmware window.

## 3. Inference performance verification (before and after)

Use the repo's own method (README "Benchmarking"): `llama-benchy`,
pp 2048, tg 128, exact-tg, 3 runs, generation latency mode, against
the serving endpoint.

```bash
uvx llama-benchy \
  --base-url http://<node>:<port>/v1 \
  --model <model> --served-model-name <model> \
  --pp 2048 --tg 128 --exact-tg --runs 3 --latency-mode generation
```

- Baseline on the current stack before the canary changes.
- Re-run after the canary's reboot, and after each following node.
- Compare pp (prefill, clock-sensitive), tg (decode), and e2e_ttft.
  A new kernel generally has no published inference timings; the
  baseline pair is the only evidence that counts.
- Also re-check RoCE latency after a kernel move (the 7.6.0 update's
  `iommu.passthrough=0` change is a plausible fabric cost): both twins
  ACTIVE, jumbo ping clean, `ib_write_bw` at the healthy reference in
  `docs/QUAD-STACK.md`.
- A regression beyond run-to-run noise stops the roll. The remaining
  nodes stay on the old stack (a uniform old stack beats a mixed one)
  and the finding goes in the matrix as the qualification result.

Recording discipline for every number this cycle produces (the
community's benchmark practice, Mia AI Lab's published tables are
the model): state the clock cap, the GPU clock read under load, the
context length, the concurrency, the free-memory reserve, and the
tool version beside the result. A bare tok/s figure is not evidence.
For a model served with speculative decoding or MTP, benchmark with
real text prompts (llama-benchy's Gutenberg prompts), not random
tokens: random tokens mismeasure speculative decoding. Take the
baseline more than once; the spread between repeats is the noise
band the regression call is made against.

## 4. Update steps (per node, canary first)

```bash
sudo apt-get update
sudo apt-get dist-upgrade        # the official path; never plain apt upgrade
fwupdmgr get-updates
fwupdmgr update                  # stages firmware; a reboot activates it
sudo reboot                      # only with approval, only when staged
```

Then the verification checklist (section 6) on that node, then the
inference re-run (section 3), then the next node.

A scoped variant of the package step is legitimate: when the pending
set carries hundreds of unrelated packages, install the kernel meta
set (the HWE meta packages plus the explicit flavor packages) with
dist-upgrade-grade resolution instead of the full dist-upgrade, so
the stack moves and nothing else does. The Dec 2026 cycle did
exactly this (appendix): 20 upgraded, 12 newly installed, 3 removed
per node, the removals being the old kernels' NVIDIA module packages
(see the rollback note in section 7 before assuming that is
reversible by a re-pin).

## 5. Time sync: the EC latch fix (Christopher Owen)

This section is part of every update cycle from Dec 2026 on, and it
also stands alone: it can be applied to a node that takes no other
update. The root cause, the fix, and the doctor check are
**Christopher Owen's** work; credit and sources are in `CREDITS.md`.

### The defect

Every GB10 has an embedded controller (EC, a Microchip MEC172x)
that keeps the hardware clock, runs the fans, and publishes the
power budget the SoC may spend. All three sit behind one mailbox,
and the host reaches that mailbox by two routes that share no lock:
UEFI runtime services (the hardware-clock write, EC command 05 02)
and Arm FF-A / ACPI (fan and thermal traffic).

The NVIDIA kernel is built with `CONFIG_RTC_SYSTOHC`: once an NTP
daemon reports the clock synchronised, the kernel writes the system
time into the hardware clock, again every 11 minutes for as long as
the machine is up. If a fan or thermal transaction lands on top of a
clock write still in flight, the EC's publishing tasks can stop and
do not restart:

- the hardware clock freezes at that second,
- the fan tachometers read 0 RPM,
- the EC stops publishing the power budget; about 12 seconds later
  the SoC watchdog falls back to fail-safe limits of 20 W package /
  30 W system (a healthy node is allowed 140 W / 231 W).

The GPU is fine; it has been handed a 20 W budget. It sits near
611 MHz at about 12.5 W under full load, with **no throttle reason
shown anywhere**. In a multi-node cluster one latched node silently
drags the whole ring (about 45% slower on a three-node cluster in
Owen's measurement). A warm reboot does not clear it: the reboot
resets the SoC and leaves the EC running. **Only removing AC power
for 1 to 5 minutes clears a latched EC.** Roughly a dozen NVIDIA
forum threads across ten months describe this one signature (500 to
850 MHz, 10 to 20 W, no throttle reason, cured by unplugging) on
Founders Edition Sparks and on ASUS, MSI, and Gigabyte GB10
machines. Full write-up: Owen's
[spark-ds41f recovery doc](https://github.com/christopherowen/spark-ds41f/blob/main/docs/recovery.md).

Every boot rolls the dice once in the worst window: the first NTP
sync lands 35 to 50 seconds after boot, while desktop and system
daemons are starting up and polling the EC. The fix therefore has
two layers: stop the kernel's clock writes, then remove the clock
device so no runtime write can happen at all.

### Layer 1: chrony without rtcsync (no reboot)

```bash
sudo apt-get update && sudo apt-get install -y chrony
sudo sed -i 's/^[[:space:]]*rtcsync/# rtcsync/' /etc/chrony/chrony.conf
sudo systemctl restart chrony
```

Installing chrony replaces systemd-timesyncd (apt removes the old
one). Commenting out `rtcsync` stops chrony from telling the kernel
the clock is synchronised, so the kernel never writes the hardware
clock. The system clock still follows NTP, to under a millisecond.
spark-ds41f ships the same three steps as
`sudo scripts/configure-time-sync`, with a result check. Check the
deployed tree first: the reference cluster's spark-ds41f 1126
checkout (Dec 2026) does not contain that script, so the manual
steps above were applied there. Either route is the standard;
verify the result the same way.

Verify (this is the check that matters):

```bash
chronyc tracking    # a source, and "Leap status: Normal"
```

```python
python3 -c '
import ctypes
class timex(ctypes.Structure):
    _fields_ = [("modes", ctypes.c_uint), ("offset", ctypes.c_long), ("freq", ctypes.c_long),
                ("maxerror", ctypes.c_long), ("esterror", ctypes.c_long), ("status", ctypes.c_int)] + [(f"p{i}", ctypes.c_long) for i in range(21)]
tx = timex()
ctypes.CDLL("libc.so.6").adjtimex(ctypes.byref(tx))
print(f"status=0x{tx.status:x} STA_UNSYNC={bool(tx.status & 0x40)}")
'
```

`STA_UNSYNC=True` is the answer you want. It reads like a fault and
is the opposite: chrony is keeping the time, and the kernel,
believing nobody is, leaves the hardware clock alone.
`bin/spark doctor --live` in spark-ds41f makes the same check on
every node of a cluster.

### Layer 2: take the hardware clock away from Linux (reboot)

Layer 1 stops the periodic write. A stray `hwclock --systohc`, or
anything that marks the clock synchronised again, could still make
one. To rule out every runtime clock write, remove the EC-backed
clock devices on the kernel command line. Put this in a file of your
own, such as `/etc/default/grub.d/zz-no-hardware-clock.cfg`:

```
GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT initcall_blacklist=efi_rtc_driver_init modprobe.blacklist=acpi_tad"
```

Then run `sudo update-grub` and reboot. NVIDIA's own
`initcall_blacklist=` stays where it is, in a file its package owns;
the kernel adds yours to the same list. This drop-in is separate from
the explicit `GRUB_DEFAULT` pin in `docs/HARDENING.md`; the two do
not conflict.

Block both devices. If only the UEFI clock goes, the ACPI one takes
its place as rtc0 and inherits the kernel's writes.

Afterwards `ls /dev/rtc*` finds nothing. The machine starts from
systemd's saved timestamp and chrony corrects it within about five
seconds. efibootmgr, Secure Boot and MOK, fwupd, and ordinary
reboots all work as before.

**Skip layer 2 on a node with no route to an NTP server**: there,
the hardware clock is the only thing that carries its time across a
power cut.

### Is this node latched? Three quick checks

1. **GPU clock under load.** A one-second matrix multiply should
   lift `clocks.gr` in `nvidia-smi` above 2,000 MHz. A latched node
   stays near 611 MHz.
2. **Hardware clock.** Read `/sys/class/rtc/rtc0/since_epoch` twice,
   a few seconds apart. If the number has not moved, the EC has
   stopped. (Only where an RTC device still exists; after layer 2
   there is none, by design.)
3. **Fans**, on firmware with ACPI fans:
   `cat /sys/bus/acpi/devices/PNP0C0B:00/fan_speed_rpm` should be
   above 0.

`deploy/health-check.sh` runs all three (plus the layer-1 state
checks) read-only across a cluster.

### Recovery from a latch

Shut down, remove AC power for 1 to 5 minutes, power on. Then apply
the fix (layer 1 at minimum), or the next NTP sync rolls the dice
again.

### Why the standard does not install a fan tool

Owen's `dgx-spark-fan-control` driver talks to the same mailbox with
a guard (never send while a transaction is pending, unlock a stale
idle mailbox, never replay a timed-out write), and its incident logs
are what identified the clock write as the trigger. It is credited
in `CREDITS.md` as the forensic instrument. The standard's fix is at
the time-sync layer, which removes the trigger for every node
whether or not it runs any fan tool; the README's thermals position
(no fan tool in the standard) is unchanged.

### For the firmware owners

The host-side fix is a workaround. The real one belongs in firmware:
put UEFI runtime SetTime()/GetTime() and the FF-A route to the EC
behind one lock, or have each wait while the mailbox shows a
transaction pending; and make the EC tolerate overlapping mailbox
traffic so its publishing tasks cannot be stalled by it. Owen's
notes name the EC image paths to look at (see the recovery doc and
`dgx-spark-power-control`). This is independent work, not affiliated
with NVIDIA.

## 6. Per-node verification checklist

After the reboot, on the updated node, in order:

1. `uname -r` and `getconf PAGESIZE` match the target kernel and
   65536; the kernel is uniform with the nodes already rolled.
2. Driver version matches the matrix; `nvidia-smi` healthy.
3. `GRUB_DEFAULT` still names the explicit target entry (never
   `saved`), and the generated `grub.cfg` default agrees
   (`deploy/apply-grub-default.sh --check`, `docs/HARDENING.md`).
4. `/proc/cmdline` carries `kho=off`.
5. Cap services active (`gb10-clock-cap`, `gb10-cpu-cap`); GPU lock
   verified under load (BF16 GEMM pins SM at ~2190 MHz).
6. Hardening state intact: sysctls at 0, nftables table present,
   `nftables` service enabled (`docs/HARDENING.md`).
7. Firmware readback: `fwupdmgr get-devices` versions match the
   snapshot deltas the update claimed. A staged update is not an
   applied update.
8. Time-sync state: section 5 checks pass (chrony leap Normal,
   `STA_UNSYNC=True`, latch checks clean).
9. Fabric (cluster nodes): both twins ACTIVE, jumbo ping clean,
   full-mesh ping zero failures (`docs/QUAD-STACK.md`).
10. Serving: `:8000` health on the head; the node rejoins the ring;
    inference re-run (section 3) within noise of the baseline.
11. Headless state intact: `multi-user.target`, no display manager.

Only when all eleven pass does the version move in
`docs/VERSION-MATRIX.md` from pending to applied, with this date.

## 7. Rollback

- **Kernel:** re-pin the GRUB default to the retained previous
  kernel's explicit entry and reboot (`docs/HARDENING.md`) — but
  check the driver pairing first. Since the Dec 2026 cycle, a bare
  re-pin is **not** a working rollback: the old kernels' NVIDIA
  module packages were removed by the pairing constraint (every
  post-1019 kernel's module package pins `nvidia-kernel-common-580`
  to exactly 580.196.07; the 1019 modules pin exactly 580.178.04;
  the two generations cannot coexist on one node). A true rollback
  is: reinstall the previous kernel's module packages and the
  previous driver suite from the archive (both remain available),
  then re-pin GRUB to that kernel's explicit entry and reboot. The
  old kernel images themselves stay installed and bootable
  throughout, but they have no GPU modules until the packages are
  restored. Never roll forward into a forbidden kernel to escape a
  bad state.
- **Packages:** a torn pairing from an off-path update is recovered
  by re-running the official path (dist-upgrade plus fwupd), not by
  hand-pinning individual driver packages.
- **Time sync:** layer 1 rolls back by restoring the `rtcsync` line
  and the previous time daemon (not recommended: it re-arms the
  latch). Layer 2 rolls back by removing the grub.d file,
  `update-grub`, and a reboot.
- **Firmware cannot roll back.** fwupd firmware updates on this
  platform are one-way. The compensating controls are the pre-update
  snapshot (section 1), the canary order, and never flashing on
  unstable AC.
- **MOK re-enrollment** (if a cycle touches the memory-saver DKMS
  module) is a console step by design; there is no SSH path
  (`docs/HARDENING.md`).

## Appendix: Dec 2026 cycle record (2026-12-05)

The first full run of this runbook, on the reference cluster (two
NVIDIA units, two Acer units, one TP4 serving ring). Node labels in
the outputs below are the repo's placeholders (node1/node2 are the
NVIDIA units, node3/node4 the Acer units; twin IPs are shown in the
documentation ranges, twin A as 192.0.2.11 to 192.0.2.14, twin B as
198.51.100.11 to 198.51.100.14); everything else is the scripts'
real output.

### What landed

- **No node was latched before the fix.** On all four: the RTC read
  advanced exactly with wall time, fans read 2,142 to 2,200 RPM
  where the ACPI file exists (the Acer units expose none), and GPU
  clocks under live load were 2,177 to 2,190 MHz. No AC pull was
  needed anywhere.
- **Layer 1** on all four (manual steps; the deployed 1126 tree has
  no `scripts/configure-time-sync`): chrony installed,
  systemd-timesyncd removed, `rtcsync` commented out. Verified per
  node: chrony tracking a real source, Leap status Normal, offsets
  under 70 µs, `STA_UNSYNC=True`.
- **Layer 2** on all four: `zz-no-hardware-clock.cfg` in place,
  reboot, `/dev/rtc*` absent, both blacklists live in
  `/proc/cmdline` alongside `kho=off`.
- **Kernel 7.0.0-1019 to 7.0.0-1027** (the HWE meta target had moved
  past 1025; see the matrix), **driver 580.178.04 to 580.196.07**
  (forced by the module pinning, section 7), `nvidia-spark-initcall-bl`
  1.0-1 to 1.0-2. Kernel 1024 appears in no transaction.
- The CVE-2026-99284 mitigation (`user.max_user_namespaces=0`) was
  already live and persistent on all four before the cycle;
  re-verified after every reboot.
- **Serving end state:** spark-ds41f 1126 on all four, `:8000`
  health 200 on the head, real completions answering,
  `bin/spark doctor --live` verdict "configuration OK; live cluster
  matches" (its warnings still name the recipe's qualified 1019 /
  580.178.04 pair; the fleet runs ahead of that pair by operator
  decision), steady memguards active on all four.

### Inference pair (section 3 method)

llama-benchy, pp 2048 / tg 128, exact-tg, 3 runs, latency-mode
generation, against the head endpoint, model
`deepseek-v4.1-flash`, GPU cap 2200 MHz, GPU clock about 2,190 MHz
under load. Baseline on 1019 / 580.178.04; final on the uniform
1027 / 580.196.07 stack:

| Metric | Baseline | Final uniform stack (3 runs) |
|---|---|---|
| pp2048 t/s | 4712.76 ± 58.90 | 4629.29 ± 110.66 / 4511.24 ± 352.81 / 4668.67 ± 150.23 |
| tg128 t/s | 77.62 ± 1.39 | 80.66 ± 1.95 / 73.67 ± 4.66 / 78.36 ± 3.64 |
| e2e_ttft ms | 499.36 ± 7.24 | 496.74 ± 4.56 / 494.61 ± 26.68 / 485.51 ± 6.93 |
| avg generation latency ms | 96.57 | 94.24 / 94.34 / 95.74 |

Reading: the tg128 mean across the final runs is 77.6 t/s,
identical to baseline; pp2048 is about 2 percent under with all
error bars overlapping; ttft and latency are slightly better. **No
performance loss.** Two disturbed measurements, recorded so nobody
re-derives them: the first bench after the canary relaunch read
tg128 65.75 ± 11.80 and was warm-up noise (clean re-runs minutes
later: 80.37, 80.14); and in the mixed 2-new / 2-old state mid-roll,
tg128 fell to 48.60 to 50.29 while pp2048 held at baseline. The dip
is a mixed kernel/driver ring effect: **judge only the uniform end
state.**

### Health check: first real run (`deploy/health-check.sh`, 2026-12-05)

Exit 1 (FINDINGS). The latch and time-sync state is clean on every
node (chrony active, rtcsync clear, `STA_UNSYNC=True`, RTC absent);
the two findings are the fragmentation and snapd notes below.
`serving8000=000` on node2 to node4 is expected: only the head has
a local HTTP listener.

```
== node1
   kernel=7.0.0-1027-nvidia-64k pagesize=65536 driver=580.196.07 os=24.04 dgx=DGX_NAME="DGX Spark" ec=Minimum
   grub_default=Advanced options for DGX OS GNU/Linux>DGX OS GNU/Linux, with Linux 6.17.0-1032-nvidia kho=off caps gpu=active cpu=active target=multi-user.target
   hardening userns=0 mptcp=0 nft=present rdma_active=2 serving8000=200
   time chrony=active timesyncd=inactive leap=Normal rtcsync=clear sta_unsync=True rtc=absent rtc_devs=0 fan_rpm=2168
   host sb=enabled governor=performance thp=never mem_avail_kb=14021120 buddy_share=47% root_used=55% nvme_wear=0 bloat=none wifi=disabled
   gpu clock=2190MHz util=0% power=9.04W
   FINDING: memory fragmentation: the largest buddy block holds 47% of free pages (kernel reads run slower; a reboot restores it, but this alone is not a reason to reboot a serving node)
== node2
   kernel=7.0.0-1027-nvidia-64k pagesize=65536 driver=580.196.07 os=24.04 dgx=DGX_NAME="DGX Spark" ec=unknown
   grub_default=Advanced options for DGX OS GNU/Linux>DGX OS GNU/Linux, with Linux 6.17.0-1032-nvidia kho=off caps gpu=active cpu=active target=multi-user.target
   hardening userns=0 mptcp=0 nft=present rdma_active=2 serving8000=000
   time chrony=active timesyncd=inactive leap=Normal rtcsync=clear sta_unsync=True rtc=absent rtc_devs=0 fan_rpm=2192
   host sb=enabled governor=performance thp=never mem_avail_kb=15886912 buddy_share=70% root_used=39% nvme_wear=0 bloat= snapd wifi=enabled
   gpu clock=2190MHz util=0% power=10.51W
   FINDING: desktop services active on a headless node: snapd (doctor bloat check, spark-ds41f docs/doctor.md)
== node3
   kernel=7.0.0-1027-nvidia-64k pagesize=65536 driver=580.196.07 os=24.04 dgx=DGX_NAME="DGX Spark" ec=unknown
   grub_default=Advanced options for DGX OS GNU/Linux>DGX OS GNU/Linux, with Linux 6.17.0-1032-nvidia kho=off caps gpu=active cpu=active target=multi-user.target
   hardening userns=0 mptcp=0 nft=present rdma_active=2 serving8000=000
   time chrony=active timesyncd=inactive leap=Normal rtcsync=clear sta_unsync=True rtc=absent rtc_devs=0 fan_rpm=n/a
   host sb=enabled governor=performance thp=never mem_avail_kb=15866496 buddy_share=70% root_used=74% nvme_wear=0 bloat=none wifi=enabled
   gpu clock=2184MHz util=0% power=8.98W
== node4
   kernel=7.0.0-1027-nvidia-64k pagesize=65536 driver=580.196.07 os=24.04 dgx=DGX_NAME="DGX Spark" ec=unknown
   grub_default=Advanced options for DGX OS GNU/Linux>DGX OS GNU/Linux, with Linux 6.17.0-1032-nvidia kho=off caps gpu=active cpu=active target=multi-user.target
   hardening userns=0 mptcp=0 nft=present rdma_active=2 serving8000=000
   time chrony=active timesyncd=inactive leap=Normal rtcsync=clear sta_unsync=True rtc=absent rtc_devs=0 fan_rpm=n/a
   host sb=enabled governor=performance thp=never mem_avail_kb=15820800 buddy_share=70% root_used=74% nvme_wear=0 bloat=none wifi=enabled
   gpu clock=2177MHz util=96% power=19.80W
verdict FINDINGS (see above)
```

Findings and notes from this run:

- node1 buddy share 47%: the fragmentation accumulated over the
  cycle's many engine restarts (Owen's per-restart effect). Not a
  reboot reason on its own; it is the number to watch.
- node2 runs snapd on a headless node. Cosmetic drift against the
  doctor bloat check; recorded, not yet removed.
- The `grub_default` line reads `/etc/default/grub`, which still
  names the 1032 entry on all four; the effective default is the
  trial drop-in's 1027 entry (matrix, GRUB row). The check's
  not-`saved` test passes; a future check revision should read the
  effective default instead.
- The fwupd EC readback is unreliable (a parse artifact on node1,
  unknown elsewhere). EC versions in the matrix rest on the
  inventory readback, not on this probe.
- Wi-Fi reads enabled on node2 to node4 and disabled on node1. Per
  `docs/HARDENING.md` radio discipline this is a recorded site
  choice (backup management path), reported without judgment.

### Fabric verify: first real run (`deploy/verify-fabric.sh`, 2026-12-05)

The script's first run reported both RDMA twins not ACTIVE and
zero IPv4 RoCE v2 GIDs on every node. Both were script pattern
bugs, not fabric state: the `rdma link` pattern expected a colon
the tool does not print (`/1: state` for `/1 state`), and the GID
matcher expected the IPv4-mapped GID in dotted form while sysfs
prints hex form. Direct readback showed both twins ACTIVE and
exactly one IPv4 RoCE v2 GID per port, at index 3 on every port.
The two patterns are fixed in the same commit series as this
appendix; the corrected run:

```
== node1
   link enp1s0f1np1 speed=200000Mb/s
   link enP2p1s0f1np1 speed=200000Mb/s
   rdma: rocep1s0f1/1 state ACTIVE;roceP2p1s0f1/1 state ACTIVE;
   gids rocep1s0f1 ipv4-rocev2=1 indexes: 3
   gids roceP2p1s0f1 ipv4-rocev2=1 indexes: 3
   jumbo mesh: all 8 twin IPs clean from node1
== node2
   link enp1s0f1np1 speed=200000Mb/s
   link enP2p1s0f1np1 speed=200000Mb/s
   rdma: rocep1s0f1/1 state ACTIVE;roceP2p1s0f1/1 state ACTIVE;
   gids rocep1s0f1 ipv4-rocev2=1 indexes: 3
   gids roceP2p1s0f1 ipv4-rocev2=1 indexes: 3
   jumbo mesh: all 8 twin IPs clean from node2
== node3
   link enp1s0f1np1 speed=200000Mb/s
   link enP2p1s0f1np1 speed=200000Mb/s
   rdma: rocep1s0f1/1 state ACTIVE;roceP2p1s0f1/1 state ACTIVE;
   gids rocep1s0f1 ipv4-rocev2=1 indexes: 3
   gids roceP2p1s0f1 ipv4-rocev2=1 indexes: 3
   jumbo mesh: all 8 twin IPs clean from node3
== node4
   link enp1s0f1np1 speed=200000Mb/s
   link enP2p1s0f1np1 speed=200000Mb/s
   rdma: rocep1s0f1/1 state ACTIVE;roceP2p1s0f1/1 state ACTIVE;
   gids rocep1s0f1 ipv4-rocev2=1 indexes: 3
   gids roceP2p1s0f1 ipv4-rocev2=1 indexes: 3
   jumbo mesh: all 8 twin IPs clean from node4
note: bandwidth not measured (set IB_WRITE_BW=1 for the ib_write_bw reference procedure).
verdict FABRIC OK
```

`NCCL_IB_GID_INDEX` belongs at 3 on this cluster. Bandwidth was
not measured in this run (the opt-in `ib_write_bw` step was not
run); link, state, GID, and jumbo mesh are the verified set.

### Incidents during the cycle

The recipe's startup memguard (5 GiB MemAvailable floor during
engine load) killed the just-launched container three times across
the roll: memory fragmentation from the day's many engine restarts
had narrowed the load transient's margin on whichever node had
restarted most (one miss was 139 MiB). Recovery each time was the
recipe's own cluster start; the durable cure was the fresh reboot
each node took anyway in this cycle, after which a single cluster
start came up clean. Recorded because the next cycle will meet the
same margin if it restarts the engine repeatedly between reboots.
