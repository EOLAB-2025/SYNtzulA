# Architecture

SYNtzulA is a near-sensor inference chip in the IHP SG13G2 130 nm technology. It has three parts:

- a **SERV** bit-serial RISC-V processor (RV32I + Zicsr) that configures the hardware, moves
  the data and sends the results;
- an **encoding front-end** that turns raw sensor samples into spikes, with two encodings
  selectable at run time: delta modulation and spike detection;
- an **SNN accelerator** that runs a fully connected spiking network of up to 4 layers, in a
  dual-core or a quad-core variant.

The weights and the input samples are stored in an external SPI flash. The results leave the
chip through a UART.

## Block diagram

<p align="center"><img src="../images/block_diagram.svg" width="850"></p>

The colours show the clock of each block (see [Clock gating](clock_gating.md)). The processor
reaches the accelerator registers and the slow timer through the bus. The SPI master moves the
samples from the flash to the input buffer and the weights to the weight memory; the processor
reads the output potentials from the neuron state memories through the registers.

Main files:

| Block | File |
|---|---|
| Chip top with I/O pads | `rtl/servant/service_ihp_chip.v` |
| SoC top | `rtl/servant/service_ihp.v` |
| Processor subsystem (SERV, RAM, timer, GPIO, bus) | `rtl/servant/new_servant.v` |
| Accelerator registers | `rtl/servant/accelerator_if.v` |
| SPI, UART, register interface | `rtl/servant/accelerator_top.v` |
| Clock gating | `rtl/servant/clock_gating.v` |
| SNN accelerator top | `rtl/syntzulu_<dual|quad>_core/Syntzulu.sv` |
| Encoding | `rtl/syntzulu_common/encoding_slot.sv` |
| SNN engine | `rtl/syntzulu_<dual|quad>_core/snn_lp.sv` |

## Address map

The bus decodes the two most significant address bits (`rtl/servant/servant_mux.v`):

| Range | Target |
|---|---|
| `0x0000_0000` – `0x3FFF_FFFF` | Processor memory: boot ROM before the end of boot, then the 8 KB RAM |
| `0x4000_0000` – `0x7FFF_FFFF` | Accelerator registers, see [Register map](register_map.md) |
| `0x8000_0000` – `0xBFFF_FFFF` | Slow timer: write = compare value, read = counter |
| `0xC000_0000` – `0xFFFF_FFFF` | GPIO: bits [31:29] read the three `buttons` inputs |

## Hardware configuration

`rtl/define.v` is the single configuration file. It is the first file of every file list, both
in simulation and in synthesis.

| Macro | Value | Meaning |
|---|---|---|
| `INPUT_SPIKE_1` | 128 | Maximum number of SNN inputs and of encoding channels |
| `NEURON_1` … `NEURON_4` | 64, 128, 64, 16 | Reset values of the topology registers. The firmware normally rewrites them. |
| `POTENTIAL_WIDTH` | 32 | Bits of the membrane potential, 16 to 32 |
| `UART_TX_BAUD` | 230400 | Baud rate of the UART transmitter on the chip |
| `CONFIGURABILITY` | defined | Topology from the registers |
| `ACCESSIBILITY` | defined | Processor access to the spike and sample memories |
| `LOW_POWER` | defined | Clock gating register |

Fixed hardware limits: 128 neurons per layer, 4 layers, 4096 (dual) or 2048 (quad) weight words.
See [SNN core](snn_core.md#limits).

## Clocks and reset

- `wb_clk` is the system clock. The UART dividers are computed for 22.2 MHz (45 ns period), so the
  baud rates scale with the clock; the testbench runs at 22.5 MHz by default (`CLK_MHZ`) and adapts
  its UART timings. The synthesis constraints use an 8 ns period, so the layout has timing margin
  well above the operating frequency.
- `spi_clk` is the clock of the SPI master and of its control: twice the frequency of `wb_clk`
  and synchronous with it (same source, rising edges aligned at the pads). The flash clock
  `o_flash_sck` runs at half of `spi_clk`, that is at the frequency of `wb_clk`, while the data
  are read. The pulses from the SPI control to the accelerator interface last two `spi_clk`
  cycles, so the `wb_clk` side samples each of them once (`DOUBLE_CLOCK` in `spi_acc_control.v`).
- `timer_clk` is the slow clock of the timer: 100 kHz for the iEEG application (one sample every
  80 µs with `TIME` = 6) and 10 kHz for sEMG; the constraints still use 122 kHz (8197 ns period). It never stops: it is what wakes the chip up.
- All the other clocks are gated copies of `wb_clk` and `spi_clk`. See [Clock gating](clock_gating.md).
- The resets are synchronous. All the clock gates are forced open during reset.

## One sampling period

The chip works in periods set by the slow timer. In the sEMG application one period is one
sample and one inference. A period goes like this (`firmware/applications/sEMG/main.c`, `irq_entry`):

1. The timer interrupt turns the general clock back on. The processor enters the interrupt routine.
2. The firmware writes `GATE_ENC` to turn on the encoding clock, then starts the SPI transfer of
   the next sample from the flash to the input buffer.
3. The firmware writes `GATE_CPU`: the processor clock stops. SPI, encoding and network
   go on by themselves.
4. When the input buffer has the whole sample, the encoding processes it channel by channel and
   streams the spikes to the network. The network clock turns on when the spikes start arriving.
5. When the last neuron of the last layer has been updated, the network clock turns off and
   `VALID_INFERENCE` goes to 1. This turns the processor clock back on.
6. The firmware reads the output potentials (`V_INFERENCE + 4*k`), sends them on the UART and
   clears `VALID_INFERENCE`.
7. The firmware writes `GATE_GENERAL`. Every clock stops except the timer one, until the next
   interrupt.

In the iEEG application one period is one sample, but the spike detection accumulates the spikes
of `SD_BIN_SIZE` samples (10 in the current firmware). Only the last sample of each group triggers an inference. See [Firmware](firmware.md#ieeg-application).

## Dual core and quad core

The two variants share the processor, the peripherals, the encoding and the register map. They
differ only in the SNN engine:

| | Dual core | Quad core |
|---|---|---|
| Neurons updated in parallel | 2 | 4 |
| Weight memory | 2 × `RM_IHPSG13_1P_2048x64` = 4096 words × 64 bits | 4 × `RM_IHPSG13_1P_1024x64` = 2048 words × 128 bits |
| Weights per memory word | 4 inputs × 2 neurons | 4 inputs × 4 neurons |
| Neuron state memories | 2 × `RM_IHPSG13_2P_256x32` | 4 × `RM_IHPSG13_2P_256x32` |
| Flash image | `flash_dual_core.txt` | `flash_quad_core.txt` |
| Die area (µm) | 2230 × 2285 | 2735 × 2485 |

The total weight capacity is the same (256 Kib). The quad core needs a total neuron count that
is a multiple of 16, the dual core a multiple of 8. The variant is selected only by the file
list (`rtl/syntzulu_dual_core/*` or `rtl/syntzulu_quad_core/*`). The firmware is the same.

## Memory macros

| Macro | Words × bits | Instances | Use |
|---|---|---|---|
| `RM_IHPSG13_1P_1024x64` | 1024 × 64 | 1 | Processor RAM (8 KB) |
| `RM_IHPSG13_1P_2048x64` | 2048 × 64 | 2 (dual) | Weights |
| `RM_IHPSG13_1P_1024x64` | 1024 × 64 | 4 (quad) | Weights |
| `RM_IHPSG13_2P_256x32` | 256 × 32, dual port | 2 (dual), 4 (quad) | Neuron membrane potentials, one per core |
| `RM_IHPSG13_1P_256x48` | 256 × 48 | 2 | Input sample buffer; encoding memory 1 |
| `RM_IHPSG13_1P_256x64` | 256 × 64 | 1 | Encoding memory 2 (deltas or spike detection thresholds) |

The boot ROM (`rtl/memorie_ihp/rom_boot.v`) is standard-cell logic, not a macro. The spike
memories, the stacks and the binning memory of the network are flip-flops.

## Chip pins

Defined in `rtl/servant/service_ihp_chip.v`:

| Pin | Direction | Function |
|---|---|---|
| `wb_clk` | in | System clock |
| `spi_clk` | in | SPI clock: twice the frequency of `wb_clk`, synchronous with it |
| `wb_rst` | in | Reset, active high |
| `timer_clk` | in | Slow clock of the timer |
| `i_rxd` | in | UART receive (firmware upload) |
| `o_txd` | out | UART transmit (results) |
| `o_flash_sck`, `o_flash_mosi`, `o_flash_ss` | out | SPI flash |
| `i_flash_miso` | in | SPI flash |
| `buttons[2:0]` | in | Read by the firmware through the GPIO register. Both applications wait at start-up until the GPIO bits [31:28] are 0, so the buttons must be low. |
| `enb_debug` | in | Enable of the boot ROM, of the processor RAM and of the input buffer read. **Must be tied high** for the chip to work. |
| `output_buffer_wr_en_debug` | out | Debug: pulses each time a group of output-layer neurons is updated (`NEURON_4/2` pulses per inference on the dual core, `NEURON_4/4` on the quad core). The testbench uses it to sample the outputs. |

Supply pads: two sets of core and I/O supply pads on the north and south sides. See
[Physical design](physical_design.md#pad-ring).

---
Previous: [Training](training.md) · Next: [Clock gating](clock_gating.md) · [Index](README.md)
