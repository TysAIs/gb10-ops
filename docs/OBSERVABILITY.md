# Observability: watching GB10 nodes between health checks

`deploy/health-check.sh` is a point-in-time verdict. This page is the
standing watch around it: scheduled checks, metrics with history,
and a flight recorder for the failure that leaves no logs. None of
it is required to run a node; all of it is how a silent problem (an
EC latch, a log-less power-off) gets noticed in hours, not weeks.

## 1. Schedule the health check

The check is read-only and its exit code is the alerting interface:
0 healthy, 1 findings, 2 a node could not be read. Run it on a
timer and alert on any non-zero exit:

```ini
# /etc/systemd/system/gb10-health-check.service
[Unit]
Description=GB10 health and drift check (read-only)
[Service]
Type=oneshot
User=gb10
ExecStart=/usr/bin/bash /home/gb10/gb10-ops/deploy/health-check.sh node1 node2 node3 node4
# Point OnFailure at your alerting unit of choice.
```

```ini
# /etc/systemd/system/gb10-health-check.timer
[Unit]
Description=Run the GB10 health check hourly
[Timer]
OnCalendar=hourly
Persistent=true
[Install]
WantedBy=timers.target
```

The latch suite inside the check (RTC advance, `STA_UNSYNC`, fan
speed, GPU clock under load) is the part that matters most: a
latched node serves slowly and reports nothing wrong anywhere else
(`docs/UPDATE-CYCLE.md` section 5).

## 2. Metrics with history, GB10-correct

A dashboard that only shows now cannot answer "when did this node
get slow". The community pattern that works on GB10:

- **node_exporter, deliberately cut down.** Run the static arm64
  binary with `--collector.disable-defaults` and a light collector
  set. The default netclass and ethtool collectors crash mid-scrape
  against the mlx5 / ConnectX-7 driver on this platform. (Pattern:
  wasson-ece/gx10-monitoring; `CREDITS.md`.)
- **GPU metrics via a textfile wrapper.** DGX OS ships no DCGM and
  no dcgm-exporter, so export `nvidia-smi` output on a short
  interval (10 s is the community norm) through node_exporter's
  textfile collector. Export the throttle reasons, not just clocks
  and temperature: `hw_thermal`, `sw_power_cap`, `hw_slowdown`,
  `hw_power_brake`. A node whose `sw_power_cap` reason lights up at
  low temperature is showing the power-delivery story in
  `docs/POWER-DELIVERY.md`, not a thermal one.
- **A dashboard is an alternative, not an addition.** MiaAI-Lab's
  sparkDash monitors a fleet of Sparks over SSH (GPU, CPU, unified
  memory, storage, network, RoCE, temperature history, alert
  notifications, a Prometheus endpoint). Sites pick one surface:
  Prometheus plus Grafana, or sparkDash. Running both buys two
  places to look and no extra truth. (Credit: `CREDITS.md`.)

## 3. Flight recorder for log-less power-offs

The power-delivery defect (`docs/POWER-DELIVERY.md`) cuts power
faster than Linux can log; after the node comes back there is
nothing to read. The fix is a recorder that writes before the event:
lightsoutfactory/gb10-blackbox is one dependency-free Python file
plus a systemd timer that fsyncs a one-minute record (all thermal
zones, GPU temperature, power, utilisation, clock, load, memory)
and keeps months of it in under 64 MB. Its post-mortem classifies
the gap before an unclean shutdown as HEAT, MEMORY, COOL, or CLEAN
from the machine's own records. Install it before you need it; it
cannot be retrofitted onto an event that already happened.
(Credit: `CREDITS.md`.)

## 4. What to alert on

- health-check exit 1 or 2 (any finding, any unreadable node).
- GPU clock low under load, or `sw_power_cap` throttle reason at
  low temperature (latch / PD wedge differential:
  `docs/POWER-DELIVERY.md`).
- Temperature approaching the abort thresholds in the README
  (79 °C class) during benchmarks.
- MemAvailable shrinking toward the site's free-memory reserve
  floor: on a unified-memory node, over-commit ends in a page
  migration livelock or a hard lock, not a clean OOM. Leave 10 to
  15 GB free as a rule of thumb; the serving recipe's own memory
  guards are the enforcement, this watch is the early warning.
