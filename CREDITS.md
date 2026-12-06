# Credits

## Christopher Owen

Author of [spark-ds41f](https://github.com/christopherowen/spark-ds41f),
the serving recipe the reference cluster runs, and of the GB10 EC
latch root-cause work this repo's update cycle is built around:

- He identified the EC mailbox latch: the kernel's hardware-clock
  write (UEFI SetTime) colliding with FF-A fan and thermal traffic
  on the shared EC mailbox, stopping the EC's power-budget
  publishing and dropping the SoC to its 20 W / 30 W fail-safe
  limits. Write-up:
  [spark-ds41f recovery doc](https://github.com/christopherowen/spark-ds41f/blob/main/docs/recovery.md).
- The fix this standard adopts (chrony without `rtcsync`, the
  `STA_UNSYNC` verification, and the kernel-command-line removal of
  the EC-backed clock devices) is his, as is the
  `bin/spark doctor --live` cluster check and the
  `scripts/configure-time-sync` helper in spark-ds41f.
- [dgx-spark-fan-control](https://github.com/christopherowen/dgx-spark-fan-control):
  the fan driver whose mailbox guard and incident logs identified
  the clock write as the latch trigger.
- [dgx-spark-power-control](https://github.com/christopherowen/dgx-spark-power-control):
  the driver that reads the SoC's own power-budget page and showed
  the mechanism (EC publishing zero for every power limit), plus the
  firmware investigation notes.

His work is independent and not affiliated with NVIDIA. Where this
repo states the latch mechanism, the fix, or the recovery procedure,
the source is Owen's published work above.

## Tyler Jerman (TysAIs)

Maintainer of this repo. Operates the four-node GB10 cluster
(two DGX Spark units, two Acer Veriton units, one TP4 serving ring)
that the standard is measured and verified against, and owns the
qualification calls recorded in `docs/VERSION-MATRIX.md`: what is
applied, what is verified, and what is forbidden.

## Also credited

See the Attribution section of the README for the clock-cap,
power-delivery, deployment-pattern, and benchmarking credits
(agjs/gb10-clock-cap, hoesing/spark-gpu-throttle-check,
miaai-lab/sparkLimiter, eugr/llama-benchy).

Added in the Dec 2026 benchmark pass (this repo measured against
the community's, gaps folded in):

- **MiaAI-Lab** — [sparkDash](https://github.com/MiaAI-Lab/sparkDash):
  the fleet dashboard option and the benchmark recording discipline
  (cap, clocks under load, context, reserve stated beside every
  number) adopted in `docs/OBSERVABILITY.md` and
  `docs/UPDATE-CYCLE.md`.
- **wasson-ece** — [gx10-monitoring](https://git.gg/wasson-ece/gx10-monitoring.git):
  the GB10-correct node_exporter pattern (disable-defaults
  collectors, `nvidia-smi` textfile GPU metrics, throttle-reason
  export) in `docs/OBSERVABILITY.md`.
- **lightsoutfactory** — [gb10-blackbox](https://github.com/lightsoutfactory/gb10-blackbox):
  the fsync flight recorder for log-less power-offs in
  `docs/OBSERVABILITY.md`.
- **Sggin1** — [DGX-SPARK](https://github.com/Sggin1/DGX-SPARK):
  the PD wedge procedure (drain the brick; vendor PD firmware
  tracks do not interchange) in the `docs/POWER-DELIVERY.md`
  differential.
- **bertholomus** — [spark-attic](https://github.com/bertholomus/spark-attic):
  the fail-closed validation model and the measured / source-checked
  / untested labelling this repo's version matrix follows.
- **NVIDIA** — the DGX Spark User Guide, OS and Component Update
  guide, System Recovery guide, and playbooks: the official update
  path, the Repair-before-Recovery tiers, and the Field Diagnostic
  RMA gate in `docs/RECOVERY.md`.
