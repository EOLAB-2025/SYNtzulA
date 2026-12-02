# Getting started

## Tools

| Step | Tool | Tested version |
|---|---|---|
| Firmware | RISC-V GNU toolchain, prefix `riscv32-unknown-elf-` ([riscv-gnu-toolchain](https://github.com/riscv-collab/riscv-gnu-toolchain)) | must support `-march=rv32i_zicsr` |
| RTL and gate-level simulation | Icarus Verilog (`iverilog`, `vvp`) from the [oss-cad-suite 2023-07-28](https://github.com/YosysHQ/oss-cad-suite-build/releases/tag/2023-07-28) | |
| Waveforms (optional) | GTKWave | |
| Synthesis | Yosys 0.52+50 (git `c894685f2`), from the [oss-cad-suite 2025-04-16](https://github.com/YosysHQ/oss-cad-suite-build/releases/tag/2025-04-16) | |
| Place and route | OpenROAD 2.0-17598-ga008522d8 (commit [`a008522d8`](https://github.com/The-OpenROAD-Project/OpenROAD/commit/a008522d8)) | |
| Back-end flow | OpenROAD Flow Scripts, tag `v3.0-2835-geec75094` (commit [`eec75094`](https://github.com/The-OpenROAD-Project/OpenROAD-flow-scripts/commit/eec750941efd6060fbccff0ce9881c5d8496bb64)), **with local changes**, see [Physical design](physical_design.md#required-changes-to-openroad-flow-scripts) | |
| Power estimation (optional) | Cadence Genus | |
| Firmware scripts | Python 3 | standard library only |
| Training scripts (optional) | Python 3 with `numpy` and `torch` (`matplotlib` optional) | |

The Makefile expects the RISC-V toolchain in `/opt/riscv32/bin`. Override it with
`RISCV=/path/to/bin` on the command line if it is installed elsewhere.

## Quick start

From the repository root:

```bash
make simulate_quad_core            # quad core, sEMG application
make simulate_dual_core IEEG       # dual core, iEEG application
```

Each simulation target:

1. builds the firmware of the selected application (`firmware/build/exe_ROM.txt`);
2. copies the flash image of the selected core (`sim/mem/<app>/flash_<core>_core.txt`) to
   `sim/mem/<app>/flash.txt`, which the SPI flash model reads;
3. compiles the design with `iverilog` and runs it with `vvp`.

The testbench uploads the firmware through the UART (the real boot sequence), then the firmware
loads the weights from the SPI flash and starts processing one sample per timer period.

## Reading the output

For every inference the testbench prints a line of the form

```
Inference #<n>: [<v0>, <v1>]
```

with the membrane potentials of the first two output neurons. It compares the first one with
the reference file `sim/target/<app>/snn_inference.txt` and prints
`#SNN inference error detected` on any mismatch. A run without error messages matches the
bit-accurate Python model.

The values computed by the chip are also written to `sim/results/<app>/snn_inference.txt`.

The simulation stops after 700 ms of simulated time. Use `VCD=1` only on netlist targets;
the RTL targets always write a waveform file (`tb_<core>_core_rtl.vcd`) that can be opened
with the GTKWave save files in `sim/gtkw/`, for example
`gtkwave tb_quad_core_rtl.vcd sim/gtkw/clocks_rtl.gtkw`.

## Speeding up the simulation

| Option | Effect |
|---|---|
| `FAST_UART=1` (default on RTL targets) | UART at about 2 Mbaud instead of the chip value. The firmware upload and the result transmission take much less simulated time. The chip itself is not changed. |
| `SKIP_BOOT=1` | The testbench writes the firmware straight into the processor RAM and skips the UART upload. |

See [Simulation](simulation.md) for all the options and for gate-level simulation, and
[Deployment flow](deployment_flow.md) for the steps from a trained network to the power estimation.

## Repository layout

```
rtl/
  define.v                 single hardware configuration file (first in every file list)
  servant/                 SoC: bus, accelerator interface, clock gating, SPI, UART, chip top with pads
  serv/                    SERV bit-serial RISC-V core (third party)
  syntzulu_common/         encoding front-end and SNN blocks shared by both variants
  syntzulu_dual_core/      Syntzulu, snn_lp, layer_lp, neuron_lp for the dual core
  syntzulu_quad_core/      the same four files for the quad core
  memorie_ihp/             wrappers around the IHP SRAM macros, boot ROM
  behavioural_ihp/         behavioural models of the IHP SRAM macros (simulation)
firmware/
  applications/sEMG, IEEG  main.c and constants.h of each application
  common/                  startup, timer, register addresses, linker script, bootloader source
  scripts/                 conversion of the binary into the testbench formats
sim/
  tb/                      testbench, SPI flash model, UART decoder
  gtkw/                    GTKWave save files
  mem/<app>/               flash images (weights + samples) and encoding preload file
  target/<app>/            reference outputs from the Python model
  results/<app>/           outputs written by the simulation (not tracked)
ORFS_setup/                OpenROAD Flow Scripts configuration (per variant + shared scripts + saved runs)
ORFS_netlists/             standard-cell models and the netlists imported from ORFS
training_scripts/          bit-accurate models, synthetic example, sEMG and iEEG training
tools/                     flash conversion, netlist analysis, Genus power package
images/                    figures used by the documentation
docs/                      this documentation
```

---
Next: [Deployment flow](deployment_flow.md) · [Index](README.md)
