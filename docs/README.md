# SYNtzulA documentation

The [top-level README](../README.md) gives a short overview and the deployment flow.
The pages below describe the design and the flows in detail.

The pages follow the deployment flow and can be read in order; each one ends with a link to
the next.

| # | Page | Contents |
|---|---|---|
| 1 | [Getting started](getting_started.md) | Tools and versions, quick start, what the output means, repository layout |
| 2 | [Deployment flow](deployment_flow.md) | From a trained network to post-layout simulation and power: which steps are needed and the commands |
| 3 | [Training](training.md) | The synthetic example, the networks ready to run, the generated files, exporting your own network |
| 4 | [Architecture](architecture.md) | SoC block diagram, address map, one sampling period step by step, dual vs quad core, memory macros, chip pins |
| | [Clock gating](clock_gating.md) | Clock tree, the five gates, turn-on/turn-off rules, firmware constraints |
| 5 | [Encoding](encoding.md) | Input buffer, delta modulation, spike detection, binning |
| 6 | [SNN core](snn_core.md) | Neuron model, configurable topology, weight layout, event-driven scheduling, output readout |
| 7 | [Firmware](firmware.md) | Build, boot over UART, the sEMG and iEEG applications, how to add an application |
| | [Register map](register_map.md) | Every accelerator register: address, fields, reset value, access |
| 8 | [Simulation](simulation.md) | RTL and gate-level simulation, Makefile options, result files, power windows and Genus package |
| 9 | [Physical design](physical_design.md) | OpenROAD Flow Scripts setup, configurations, constraints, required ORFS changes, saved runs |
| | [Known limitations](known_limitations.md) | Tapeout blockers, flow and verification gaps, future possible improvements, usage limits |

## Conventions

- Addresses are byte addresses as seen by the processor, written in hexadecimal.
- "Dual core" and "quad core" are the two variants of the SNN accelerator
  (`rtl/syntzulu_dual_core`, `rtl/syntzulu_quad_core`). Everything else is shared.
- "sEMG" and "iEEG" are the two example applications. The hardware is the same for both:
  the application only selects the firmware, the weights and the test files.
- File references such as `rtl/servant/clock_gating.v` are relative to the repository root.
