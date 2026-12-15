# Register map

The accelerator registers are decoded in `rtl/servant/accelerator_if.v`. The C names are the
ones defined in `firmware/common/peripherals.h`. All accesses are 32-bit.

Bits [27:20] of the address select the group, bits [19:16] the register in the group.
Unused bits of a read value are 0. Writes to read-only registers are ignored.

## Summary

| Address | C name | Access | Reset | Description |
|---|---|---|---|---|
| `0x4000_0000` | `SPI_ADDR` | R/W | – | Flash byte address of the next transfer (24 bits) |
| `0x4001_0000` | `SNN_ADDR` | R/W | – | Destination of the transfer: 1–4 weights, 5 input buffer |
| `0x4002_0000` | `SPI_READ_SIZE_ADDR` | R/W | – | Bytes to transfer |
| `0x4003_0000` | `SPI_START_ADDR` | R/W | 0 | Write 1 to start; reads 1 while the transfer is running |
| `0x4010_0000` + 4·n | `V_INFERENCE` | R | – | Membrane potential of output neuron n |
| `0x401E_0000` | `VALID_INFERENCE_RST` | R/W | 0 | While bit 0 = 1, `VALID_INFERENCE` is cleared |
| `0x401F_0000` | `VALID_INFERENCE` | R | 0 | 1 = inference complete, outputs not yet acknowledged |
| `0x4020_0000` | `UART_DATA_ADDR` | R/W | 0 | Byte to transmit |
| `0x4021_0000` | `UART_SEND_ADDR` | W | – | Write 1 to transmit `UART_DATA_ADDR` |
| `0x4022_0000` | `UART_READY_ADDR` | R | – | 1 = transmitter ready for the next byte |
| `0x4023_0000` | `UART_HP` | R/W | 0 | Not used by the current firmware |
| `0x4030_0000` + 4·i | `SPIKE_MEM_1` | R | – | Debug: spike memory 1, word i (4 bits) |
| `0x4040_0000` + 4·i | `SPIKE_MEM_2` | R | – | Debug: spike memory 2, word i (4 bits) |
| `0x4050_0000` + 4·i | `SAMPLE_MEM` | R/W | – | Input buffer, word i (16 bits) |
| `0x4060_0000` | `ENCODING_BYPASS` | W | – | No effect on this chip (bypass tied off in `service_ihp.v`) |
| `0x4061_0000` | `ENCODING_SELECT` | R/W | 0 | 0 = delta modulation, 1 = spike detection |
| `0x4062_0000` | `ENCODING_CHANNELS` | R/W | 16 | Active encoding channels |
| `0x4063_0000` | `SD_THR_GAIN_ADDR` | R/W | 4 | Spike detection: threshold gain (4 bits) |
| `0x4064_0000` | `SD_REF_PERIOD_ADDR` | R/W | 10 | Spike detection: refractory period in samples (5 bits) |
| `0x4065_0000` | `SD_BIN_SIZE_ADDR` | R/W | 10 | Spike detection: samples per bin, i.e. per inference (5 bits) |
| `0x4070_0000` | `SNN_INPUT_CHANNELS` | R/W | 128 | Inputs of the first layer |
| `0x4071_0000` … `0x4074_0000` | `NEURON_1_ADDR` … `NEURON_4_ADDR` | R/W | 128 each | Neurons of layers 1–4. Reset value and maximum: `NEURON_1` … `NEURON_4` in `rtl/define.v` |
| `0x4079_0000` | `LAYERS_ADDR` | R/W | 4 | Number of layers |
| `0x407A_0000` | `POTENTIAL_WIDTH_ADDR` | R | 32 | Bits of the membrane potential (`POTENTIAL_WIDTH` in `rtl/define.v`) |
| `0x407B_0000` | `NEURON_RESET_ADDR` | R/W | 0 | Reset after a spike: 0 = to zero, 1 = subtraction of the threshold |
| `0x4080_0000` | `CLOCK_GATING` | R/W | 0 | Clock gating requests, see below |
| `0x4090_0000` … `0x4093_0000` | `VOLTAGE_DECAY_1_ADDR` … `_4_ADDR` | R/W | 0 | Decay of layers 1–4 (14 bits) |
| `0x4094_0000` … `0x4097_0000` | `THRESHOLD_1_ADDR` … `_4_ADDR` | R/W | 0 | Threshold of layers 1–4 (signed) |
| `0x4100_0000` | `UART_RX_FULL` | R | – | 1 = a received byte is available |
| `0x4101_0000` | `UART_RX_BYTE` | R | – | Received byte; reading it consumes it |
| `0x4200_0000` | `FINISH_BOOT` | W | 0 | Bootloader only: end of boot, see [Firmware](firmware.md#boot) |
| `0x4400_0000` + 4·i | `RAM_BOOT` | W | – | Bootloader only: writes word i of the processor RAM |

Registers NEURON_5 … NEURON_8 (`0x4075_0000` … `0x4078_0000`) are defined in `peripherals.h`
but not implemented in the hardware.

## SPI transfer

A transfer copies `SPI_READ_SIZE_ADDR` bytes from the flash, starting at `SPI_ADDR`, to the
destination selected by `SNN_ADDR`. The data is moved in 16-bit words (two flash bytes, the
first one in the upper half).

| `SNN_ADDR` | Destination |
|---|---|
| 1 – 4 | Weight memory, write lane 1 – 4 (see [SNN core](snn_core.md#weight-memory)) |
| 5 | Input buffer of the encoding (one sample) |

Sequence:

```c
DEV_WRITE(SPI_ADDR, flash_address);
DEV_WRITE(SNN_ADDR, destination);
DEV_WRITE(SPI_READ_SIZE_ADDR, bytes);
DEV_WRITE(SPI_START_ADDR, 1);
while (DEV_READ(SPI_START_ADDR));     // optional: wait for the end
```

The weight write address restarts from 0 at every transfer.

`SNN_ADDR` must not be written while a transfer is running: on the quad core the synthesis
constraints assume that this register is stable for two cycles towards the weight memories.

## Inference status and outputs

- `VALID_INFERENCE` is set by the network at the end of an inference and stays at 1 until the
  firmware writes 1 and then 0 to `VALID_INFERENCE_RST`.
- `V_INFERENCE + 4*n` returns the membrane potential of neuron n of the last layer,
  sign-extended to 32 bits. The read takes one extra bus cycle.
- The potentials are read from the neuron state memories, so they stay valid until the next
  inference starts.

## Topology, decay and thresholds

All counts must be multiples of 4. See [SNN core](snn_core.md#limits) for the full list of constraints.

- `SNN_INPUT_CHANNELS`, `NEURON_x`: 8-bit fields.
- `LAYERS_ADDR`: 3-bit field. The engine is designed for 4 layers; the training and export
  scripts support only 4.
- `VOLTAGE_DECAY_x`: 14-bit multiplier. Each step the potential becomes
  `(V * decay) >> 12` (rounded toward zero). 4096 means no decay. Values above 4096 are not supported.
- `THRESHOLD_x`: signed. The firmware writes 32 bits; the hardware saturates the value to
  `POTENTIAL_WIDTH` bits. To make a layer never spike (the output layer), write `0x7FFFFFFF`.

Decay and thresholds reset to 0: the firmware must write them before the first inference.

- `NEURON_RESET_ADDR` (`0x407B_0000`, bit 0, reset 0): reset of the potential after a spike, for all
  the layers. 0 = back to zero, 1 = the threshold is subtracted. Write it before the first inference.

## Encoding

- `ENCODING_SELECT`: change it only while the encoding is idle.
- `ENCODING_CHANNELS`: multiple of 4. Maximum 128 in spike detection, 64 in delta modulation.
  It is independent of `SNN_INPUT_CHANNELS`. Delta modulation produces 2 inputs per channel, so
  with 16 channels the network has 32 inputs.
- `SD_THR_GAIN_ADDR`: 1 to 15. A spike needs `e > gain * THR`.
- `SD_REF_PERIOD_ADDR`: 1 to 16 (`REF_PERIOD` in `Syntzulu.sv`). After a spike the channel stays
  silent for the next `SD_REF_PERIOD - 1` samples; 1 disables the refractory period.
- `SD_BIN_SIZE_ADDR`: 1 to 16 (`MAX_BIN` in `Syntzulu.sv`). The firmware must count the samples
  of a bin with the same value (`SAMPLES_PER_STEP` in the iEEG firmware).
- The three spike detection settings must be written with the encoding idle, before the
  first sample. Values outside the ranges are not checked.
- `SAMPLE_MEM`: direct processor access to the input buffer, for debugging. Every write also
  advances the internal write pointer of the buffer. Any access turns on the encoding clock.

## Clock gating register

`CLOCK_GATING` at `0x4080_0000`. Every write replaces all the bits.
See [Clock gating](clock_gating.md) for the complete rules.

| Bit | C name | Effect |
|---|---|---|
| 0 | `GATE_SPI` | Stored, no effect |
| 1 | `GATE_SNN` | Stored, no effect: the network clock is controlled by the hardware |
| 2 | `GATE_ENC` | Turns on the encoding clock (one-cycle pulse on the write). The hardware turns it off after the sample. |
| 3 | - | Unused, reads 0 |
| 4 | `GATE_GENERAL` | Full turn-off: stops every clock until the next timer interrupt |
| 5 | `GATE_CPU` | Stops the processor clock until `VALID_INFERENCE` = 1. No effect if the inference is already ready. |

Reading returns the stored bits in [5:0]; bit 3 always reads 0. Bits 4 and 5 read 0 again once the hardware has cleared the request:
bit 4 at wake-up, bit 5 when the inference is ready.

---
Previous: [Firmware](firmware.md) · Next: [Simulation](simulation.md) · [Index](README.md)
