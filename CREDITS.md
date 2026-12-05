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
