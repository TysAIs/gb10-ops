# GB10 power-delivery defect

## Summary

Certain GB10 units hard power-off under sustained GPU load, with no
warning, no logs, no graceful shutdown. The box just dies.

**It's not thermal.** Crashes happen at 79–82°C / ~88–92W, well below
the 95°C thermal trip point. This is a power-delivery defect.

## NVIDIA's position

- Acknowledged: July 27, 2026
- No fix shipped as of Oct 2026
- "This behavior only occurs in certain units." RMA recommended
- RMA path functional; 2 of 6 documented cases resolved by replacement

## Why the clock cap works

The cap keeps GPU power below the ~88W danger zone:

| Clock | Power (inference) | Power (GEMM stress) |
|---|---|---|
| Uncapped (~2455 actual) | ~47W | 87W |
| 2200 MHz | 27W | ~50W (est) |
| 2000 MHz | 21W | ~40W (est) |

Measured Oct 16, 2026 on healthy units via llama-benchy and cuBLAS GEMM.

## Test results (Oct 16, 2026)

**llama-benchy sweep** (pp=2048, tg=128, 3 runs):
- 2200 MHz: 3,009 tok/s prefill
- 2100 MHz: 2,905 tok/s prefill
- 2000 MHz: 2,880 tok/s prefill
- Decode: ~73 tok/s (memory-bound, flat across caps)

**GEMM stress** (60 samples, uncapped):
- Avg power: 87.4W, peak: 89.7W
- Result: SURVIVED (healthy unit), but zero safety margin

## Differential: two wedges park the GPU near 611 MHz

A GB10 GPU sitting near 611 MHz at low power with **no throttle
reason shown** has (at least) two distinct causes, and they do not
share a cure. Tell them apart before unplugging anything:

| Check | EC latch | PD wedge |
|---|---|---|
| Hardware clock (`/sys/class/rtc/rtc0/since_epoch`, read twice) | **Frozen** | Advancing |
| Fan tachometers | Read 0 | Normal |
| Published power budget | EC stopped publishing; SoC on 20 W / 30 W fail-safe | PD controller in its fallback P-state (~13 W class) |
| Cure | Shutdown, AC out 1 to 5 minutes, then the time-sync fix (`docs/UPDATE-CYCLE.md` section 5) | Drain the **brick** (below), then PD firmware via fwupd, then drain the brick again |

The PD wedge lives in the power brick: the PD microcontroller is in
the brick, so unplugging the cable at the node, rebooting, or
holding the power button does not clear it. The cure is to remove
power from the brick itself: disconnect the brick from the wall and
from the node, wait, reconnect. After a PD firmware flash, drain
the brick a second time before judging the result. PD firmware is
vendor-track-specific (the Founders Edition track and the ASUS
track, for example, carry different version numbers and do not
interchange); flash only your vendor's signed track. (Community
procedure: Sggin1/DGX-SPARK, `GX10_PD_Throttle_Fix.md`;
`CREDITS.md`. The EC latch column is Owen's root cause,
`docs/UPDATE-CYCLE.md` section 5.)

One row needs a post-fix reading: on a node where layer 2 of the
time-sync standard is applied, `/sys/class/rtc/rtc0` does not exist
at all. That absence is the fix working, not a third state: with no
EC-backed clock device, the kernel has nothing to write, so the
latch column cannot start. Judge such a node by the fan and
power-budget rows.

## Recovery

- A hard power-off needs **AC unplugged for 30–60 seconds**; a reboot
  does not fix it.
- **Wake-on-LAN does not reliably wake GB10 nodes**: the EC cuts NIC
  standby power in S5 (proven on fleet hardware).
- Real remote recovery: UEFI *After Power Loss → Auto Boot* plus a
  switched PDU / smart plug, so a dead node can be power-cycled and
  boots itself when power returns.

## Recommendation

**2200 MHz** is the standard: proven safe across multiple units, best
balance of performance and safety for 24/7 operation. The margin is
38 W against the worst-case GEMM draw that the cap still allows
(~50 W), and 61 W against the inference figure it actually runs at
(27 W); both are quoted against the 88 W defect threshold above.
