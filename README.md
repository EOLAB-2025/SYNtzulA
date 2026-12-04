# SYNtzulA

**SYNtzulA** is the open-source ASIC implementation of **SYNtzulu**, a RISC-V controlled
spiking neural network (SNN) processor for near-sensor inference, originally developed on FPGA.
It targets the IHP SG13G2 130 nm open PDK and is implemented with open-source tools
(Icarus Verilog, Yosys, OpenROAD).

The chip has three main parts:

- **RISC-V softcore**: a SERV bit-serial processor (RV32I + Zicsr) that configures the
  hardware, moves the data and sends the results.
- **Encoding front-end**: converts the raw sensor samples into spikes. Two encodings can be
  selected at run time:
  - **delta modulation**, with 8-bit samples, up to 64 channels and one inference per sample;
  - **spike detection**, with 16-bit samples, up to 128 channels, an adaptive threshold and
    10-sample binning.
- **SNN accelerator**: a fully connected network of leaky integrate-and-fire neurons with
  event-driven processing. It supports up to 4 layers of up to 128 neurons, 8-bit weights and
  32-bit membrane potentials. The topology, decays and thresholds are set by the firmware at
  run time.

The weights and the samples are read from an external SPI flash. The results are sent on a UART.
Fine-grained clock gating turns off every block that is not working; between two samples only
the timer stays on.

The SNN accelerator comes in two variants, **dual-core** and **quad-core**: they update 2 or 4
neurons in parallel and share everything else.

<table>
  <tr>
    <th>Dual-core (2230 × 2285 µm)</th>
    <th>Quad-core (2735 × 2485 µm)</th>
  </tr>
  <tr>
    <td align="center" valign="bottom"><img src="images/dual_core.png" width="362"></td>
    <td align="center" valign="bottom"><img src="images/quad_core.png" width="440"></td>
  </tr>
</table>

The two layouts are drawn at the same scale. They come from the OpenROAD Flow Scripts run set in `ORFS_setup/config_dual_core.mk`
and `ORFS_setup/config_quad_core.mk` (`FLOW_VARIANT` = `spike_detection_final`), image
`reports/ihp-sg13g2/<DESIGN_NICKNAME>/<FLOW_VARIANT>/final_all.webp.png`.

## Power consumption

<div align="center">

| | Inference | SPI read | Idle |
|:---:|:---:|:---:|:---:|
| **Dual-core** | 7.60 mW | 4.54 mW | 0.195 mW |
| **Quad-core** | 10.30 mW | 4.68 mW | 0.257 mW |

</div>

Post-layout estimates with a 22.5 MHz system clock and a 45 MHz SPI clock, at the typical corner
(1.20 V, 25 °C), from the switching activity of the post-layout simulation of the iEEG
application (spike detection, 24 → 64 → 128 → 64 → 16 network, one sample every 82 µs):

- **Inference**: the SNN accelerator updating the network; it lasts 37.2 µs on the dual core and
  19.8 µs on the quad core.
- **SPI read**: one sample read from the flash (19 µs).
- **Idle**: general clock stopped by the clock gating, only the timer running.

The power is estimated with Cadence Genus: see [Simulation](docs/simulation.md#power-estimation-with-genus) for how the windows
are measured.

## Architecture

<p align="center"><img src="images/architecture.svg" width="850"></p>

The RISC-V processor drives the chip through the configuration registers. The SPI master reads
the samples and the weights from the external flash; the selected encoding turns the samples
into spikes for the 4-layer SNN accelerator, and the processor sends the output potentials on
the UART. The clock gating block gives each block its own clock and stops it when the block is
idle; the slow timer wakes the chip up at every sample. See [Architecture](docs/architecture.md)
for the detailed block diagram.

## Deployment flow

<p align="center"><img src="images/deployment_flow.svg" width="600"></p>

A network is trained in Python with the chip arithmetic and exported to a flash image (weights
and samples), the firmware constants and the reference outputs. The network is not part of the
hardware: if it fits the hardware limits, it runs on the existing layout, and the RTL and
post-layout simulations check it against a bit-accurate model. Only a change to the RTL needs a
new synthesis and back-end flow. See [Deployment flow](docs/deployment_flow.md).

## Documentation

The pages follow the flow: start from the first one.

| # | Page | Contents |
|---|---|---|
| 1 | [Getting started](docs/getting_started.md) | Tools and versions, quick start, repository layout |
| 2 | [Deployment flow](docs/deployment_flow.md) | From a trained network to post-layout simulation and power, step by step |
| 3 | [Training](docs/training.md) | The synthetic example, the networks ready to run, the generated files |
| 4 | [Architecture](docs/architecture.md) | Block diagram, address map, one sampling period, dual vs quad core, pins |
| | [Clock gating](docs/clock_gating.md) | Clock tree and gating rules |
| 5 | [Encoding](docs/encoding.md) | Delta modulation and spike detection |
| 6 | [SNN core](docs/snn_core.md) | Neuron model, topology limits, weight layout, scheduling, outputs |
| 7 | [Firmware](docs/firmware.md) | Build, boot, the sEMG and iEEG applications |
| | [Register map](docs/register_map.md) | All the accelerator registers |
| 8 | [Simulation](docs/simulation.md) | RTL and gate-level simulation, options, power estimation |
| 9 | [Physical design](docs/physical_design.md) | OpenROAD Flow Scripts setup, constraints, required ORFS changes |
| | [Known limitations](docs/known_limitations.md) | What to be aware of |

## Citation

If you wish to cite this work, please use the following:

```bibtex
@ARTICLE{11303250,
  author={Martis, Luca and Leone, Gianluca and Raffo, Luigi and Meloni, Paolo},
  journal={IEEE Transactions on Computer-Aided Design of Integrated Circuits and Systems},
  title={SYNtzulA: Open Hardware for Near-Sensor SNN Inference},
  year={2025},
  volume={},
  number={},
  pages={1-1},
  keywords={Neuromorphics;Energy efficiency;Field programmable gate arrays;Hardware;Throughput;Computer architecture;Power demand;Program processors;Energy consumption;Spiking neural networks;Spiking Neural Networks;Open Hardware;ASIC;Low Power},
  doi={10.1109/TCAD.2025.3645186}}
```

## License, ownership and authors

This software was developed at the Department of Electrical and Electronic
Engineering (DIEE), University of Cagliari, Italy. All economic rights belong
to the University of Cagliari. It is released under the MIT license (see [LICENSE](LICENSE));
the licence is non-exclusive and does not transfer ownership.
Files copied from or derived from third-party projects keep their original licences:
see [THIRD_PARTY.md](THIRD_PARTY.md).

Authors: Martis, Luca and Leone, Gianluca and Raffo, Luigi and Meloni, Paolo.
