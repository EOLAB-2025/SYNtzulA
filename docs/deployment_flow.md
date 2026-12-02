# Deployment flow

This page shows the steps from a trained network to its post-layout simulation and power
estimation, and which steps can be skipped.

<p align="center"><img src="../images/deployment_flow.svg" width="700"></p>

The network is not part of the hardware: the weights and the samples are in the SPI flash, the
topology, decays and thresholds are written by the firmware, and the firmware is uploaded
through the UART at boot. So a network that fits the hardware limits runs on the existing layout:
only the flash image and the firmware change, and the back-end flow (steps 5–7) is not needed.
The back-end flow is needed only when the RTL changes.

## Does the network fit?

The hardware limits are listed in [SNN core](snn_core.md#limits). In short:

- at most 128 network inputs and 128 neurons per layer, in multiples of 4;
- 4 layers;
- all the weights in 4096 × 64 bits (Σ (inputs/4) · (neurons/2) ≤ 4096 words on the dual core);
- 8-bit samples with at most 64 channels (delta modulation) or 16-bit samples with at most 128
  channels (spike detection);
- membrane potential on `POTENTIAL_WIDTH` bits (32).

The export script checks them (`check_topology` in `training_scripts/common/syntzula_hw.py`) and
prints a warning for each one that is not met. The hardware does not check them.

If the network does not fit, change the hardware: the parameters in `rtl/define.v` (see
[Architecture](architecture.md#hardware-configuration)) and, for a larger weight memory, the
memory macros (see [Architecture](architecture.md#memory-macros)). Then follow the whole flow,
including steps 5–7.

## Steps

| Step | Command | What it does | Details |
|---|---|---|---|
| 1–2. Training and export | `python3 training_scripts/synthetic_demo.py sEMG` | Trains a network and writes the flash images, the encoding preload file, `constants.h` and the reference outputs | [Training](training.md) |
| 3. Firmware | built by every simulation target | `constants.h` comes from the export. `main.c` changes only for a new application. | [Firmware](firmware.md) |
| 4. RTL simulation | `make simulate_quad_core` | Simulates the RTL and compares every inference with the reference outputs | [Simulation](simulation.md) |
| 5. Synthesis | `make setup_orfs`, then in ORFS `make DESIGN_CONFIG=... synth` | Yosys synthesis of the chip with its pads | [Physical design](physical_design.md) |
| 6. Post-synthesis simulation | `make simulate_service_ihp_quad_core_PostSintesi` | Same test on the synthesized netlist | [Simulation](simulation.md#gate-level-simulation) |
| 7. Back-end flow | in ORFS `make DESIGN_CONFIG=...` | Floorplan, placement, clock tree, routing, final netlist, SPEF | [Physical design](physical_design.md) |
| 8. Post-layout simulation | `make simulate_service_ihp_quad_core_PostLayout` | Same test on the final netlist | [Simulation](simulation.md#gate-level-simulation) |
| 9. Power estimation | `make simulate_service_ihp_quad_core_PostLayout POWER=1 SKIP_BOOT=1`, then `make genus_power CORE=quad` | Records the activity of the inference, idle, SPI and UART windows, and builds the Genus package | [Simulation](simulation.md#power-estimation-with-genus) |

The commands are for the quad core and the sEMG application. Use `dual` instead of `quad` for
the dual core, and add `IEEG` to any simulation target for the iEEG application.

### 1–2. Training and export

`training_scripts/synthetic_demo.py` trains a small network on synthetic data with the
arithmetic of the chip and exports it. The export writes all the files that the simulation and
the firmware read, and copies them to their places in the repository. To run your own network,
call the same export function with your weights. See [Training](training.md).

### 3. Firmware

The firmware of each application is in `firmware/applications/<APP>/`. The export rewrites
`constants.h` (topology, decays, thresholds, flash layout), so a new network of an existing
application needs no change to `main.c`. A new application needs its own `main.c` and a few
lines in the Makefile, see [Firmware](firmware.md#adding-an-application).

### 4. RTL simulation

```bash
make simulate_quad_core            # or simulate_dual_core; add IEEG for the iEEG application
```

The target builds the firmware, copies the flash image of the selected core to
`sim/mem/<app>/flash.txt` and runs the testbench. The testbench uploads the firmware through the
UART, the firmware loads the weights from the flash, and the chip processes one sample per timer
period. Every inference is compared with `sim/target/<app>/snn_inference.txt`: a run without
`#SNN inference error detected` matches the Python model. See
[Getting started](getting_started.md#reading-the-output).

### 5–7. Synthesis and back-end flow

Only when the RTL was changed. Set a new `FLOW_VARIANT` in `ORFS_setup/config_<core>_core.mk`,
then install the configuration in OpenROAD Flow Scripts and run it:

```bash
make setup_orfs OPENROAD_PATH=/path/to/OpenROAD-flow-scripts
cd /path/to/OpenROAD-flow-scripts/flow
make DESIGN_CONFIG=./designs/ihp-sg13g2/SYNtzulA/config_quad_core.mk synth   # step 5
make DESIGN_CONFIG=./designs/ihp-sg13g2/SYNtzulA/config_quad_core.mk         # step 7
```

Between the two, `make simulate_service_ihp_quad_core_PostSintesi` (step 6) simulates
`1_synth.v`. It is slow, but it finds synthesis problems before the much longer back-end flow. ORFS needs local changes, see
[Physical design](physical_design.md#required-changes-to-openroad-flow-scripts).

### 8. Post-layout simulation

```bash
make simulate_service_ihp_quad_core_PostLayout
```

The target copies `6_final.v` from the results of the ORFS run named by `FLOW_VARIANT`, adds
the encoding preload file, and runs the same test on the netlist. The netlists are not stored in
this repository: the first time, run steps 5–7 once with the RTL as it is. That layout then
serves every network that fits. Netlist simulations take much longer than the RTL one;
`HEARTBEAT=1000000` prints one line per simulated millisecond.

### 9. Power estimation

```bash
make simulate_service_ihp_quad_core_PostLayout POWER=1 SKIP_BOOT=1
make genus_power CORE=quad
```

The first command records the activity of the windows around one inference. The second builds
a package with the final netlist, SPEF, liberty files, VCD and one Genus script per window. See
[Simulation](simulation.md#power-estimation-with-genus).

---
Previous: [Getting started](getting_started.md) · Next: [Training](training.md) · [Index](README.md)
