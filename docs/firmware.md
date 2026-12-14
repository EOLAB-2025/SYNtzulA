# Firmware

The firmware runs on the SERV processor (RV32I + Zicsr, bit-serial). It configures the
encoding and the network, loads the weights, paces the sampling with the timer and sends
the results on the UART.

```
firmware/
  applications/sEMG/   main.c, constants.h   delta modulation, one inference per sample
  applications/IEEG/   main.c, constants.h   spike detection, one inference every 10 samples
  common/              startup.c, timer.c/.h, peripherals.h (register addresses), linker.lds
  common/bootloader/   ROM.c: source of the boot program (not compiled by the Makefile)
  scripts/             makehex.py, formatta_exa_for_ROM.py
  build/               build results (not tracked)
```

## Build

```bash
cd firmware
make compile app=sEMG        # or app=IEEG
```

Output in `firmware/build/`:

| File | Content |
|---|---|
| `exe.elf` | Linked program |
| `exe.hex` | 32-bit words, for `$readmemh` |
| `exe_ROM.txt` | One byte per line: the image the testbench sends through the UART |

Flags: `-march=rv32i_zicsr -mabi=ilp32 -O3`. The simulation targets of the top-level Makefile
rebuild the firmware of the selected application by themselves.

The linker script places the code at `0x000`–`0x8FE` and the data and stack at
`0x900`–`0xC2F`, in the processor RAM.

## Boot

At reset the processor runs the boot program in ROM (`rtl/memorie_ihp/rom_boot.v`; the C
source is `firmware/common/bootloader/ROM.c`). It receives the application through the UART
and writes it into the RAM:

1. Before each byte it expects, the chip sends `0x01` on its UART output; the host answers
   with one byte.
2. The first two bytes are the number of 32-bit words, most significant first.
3. Then each word arrives as four bytes, most significant first, and is written into the RAM
   through `RAM_BOOT`.
4. At the end the boot program writes `FINISH_BOOT`. The memory map switches from the ROM to the
   RAM and the processor restarts from address 0, running the application.

The chip receives at 87 clock cycles per bit, about 259 kbaud with the 22.5 MHz clock. In
simulation with `FAST_UART=1` it uses 11 cycles per bit. With `SKIP_BOOT=1` the testbench writes
the RAM directly and skips the upload.

## Start-up of an application

Both applications do the same at start-up (`main()`):

1. Write `CLOCK_GATING` = 0 (all clocks on).
2. Write `ENCODING_SELECT`, `ENCODING_CHANNELS`, `SNN_INPUT_CHANNELS`.
3. Read `POTENTIAL_WIDTH_ADDR`: up to 16 bits, each output is sent as 2 bytes, otherwise as 4.
4. Write the topology (`NEURON_1..4`, `LAYERS`), the decays and the thresholds.
5. Wait until the GPIO buttons are released (bits [31:28] = 0).
6. Load the four weight lanes from the flash (`load_data(WEIGHT_x_ADDR, x, WEIGHT_DEPTH)`).
7. Start the timer and enable the timer interrupt.

The outputs are sent on the UART most significant byte first, one value per output neuron.

## Timer

The timer counts cycles of the slow clock `timer_clk` (12.2 kHz for iEEG, 10 kHz for sEMG). Writing the timer address sets
the compare value `TIME` and restarts the counter. The interrupt period is `TIME` slow-clock
cycles, and the interrupt line stays high for one of them. With `TIME` = 1 there is one period
per slow-clock cycle and the line stays high.

| Application | `TIME` | Period |
|---|---|---|
| sEMG | 50 | 5 ms |
| iEEG | 1 | 82 us |

The interrupt routine `irq_entry()` is entered directly from `mtvec`. It ends with a normal
return, not `mret`: it returns into `main()`, right after the call that set the timer, where an
assembly block re-enables the interrupts. **The call to `mtimer_set_raw_time_cmp` and the block
that follows must stay the last instructions of `main()`**, and `irq_entry()` must not call
non-inline functions. See the comments in `firmware/applications/IEEG/main.c`.

## sEMG application

Delta modulation, 16 channels (32 network inputs), layers of 32, 32, 16 and 16 neurons, with
2 real outputs (the output layer is padded to 16).

Every timer period (`irq_entry`):

1. `GATE_ENC`, then SPI transfer of the next sample (16 bytes) to the input buffer.
2. `GATE_CPU`: the processor sleeps until the inference is ready.
3. Send the `OUTPUTS` = 2 output potentials on the UART, clear `VALID_INFERENCE`.
4. `GATE_GENERAL`: everything off until the next interrupt.

## iEEG application

Spike detection, 23 channels padded to 24 with a channel that is always zero (16-bit samples, 24 network inputs), layers of 64, 128, 64 and 16
neurons, with 2 real outputs.
One sample per timer period; one inference every `SAMPLES_PER_STEP` = 12 samples. At start-up the
firmware writes the spike detection settings (`SD_THR_GAIN`, `SD_REF_PERIOD`, `SAMPLES_PER_STEP`)
and `NEURON_RESET` into their registers.

Every timer period (`irq_entry`):

- **Every sample:** `GATE_ENC`, start of the SPI transfer of the sample
  (`2*CHANNELS` bytes), then at once the turn-off request (`GATE_GENERAL`). The
  hardware stops the processor clock right after the request, before the `mret`, and the general
  clock when the sample has been read and the spike detection has processed it (7 cycles per
  channel). The `mret` runs at the next timer interrupt and the routine is entered again.
- **Inference:** the hardware counts the samples of the step and starts the inference after the
  last one; the firmware does not know which sample it is. The general clock stays on until the
  inference has ended, also across the next timer interrupt if the inference lasts longer than
  a period: the following samples are then loaded and encoded while the network works.
- **Outputs:** with `SEND_UART` = 0 (default) the routine does not look at the inference:
  `VALID_INFERENCE` is neither read nor cleared (it has no effect on the hardware) and every
  interrupt runs the same instructions. With `SEND_UART` = 1 every interrupt first reads
  `VALID_INFERENCE`; if it is 1, the routine sends the outputs on the UART and clears it before
  starting the new sample, so the outputs are read with the network idle. The transmission
  lasts longer than a 12.2 kHz sampling period, so it is not compatible with real-time
  operation. The outputs stay readable in `V_INFERENCE` until the next inference.
- **Real time:** the work of the processor for a sample must end before the next timer interrupt,
  and the inference must end before the last sample of the next step is delivered. The testbench
  prints `#[REAL TIME VIOLATED ...]` when the spikes of the next step reach the network while
  the inference is still running, or when a sample is loaded late (a timer period was skipped),
  and a `#[REAL TIME OK|VIOLATED ...]` summary after every inference. An inference that lasts
  longer than a timer period is not a violation by itself.
- No wait is needed before the `mret`: the processor clock stops right after the turn-off
  request and the `mret` runs at the next timer interrupt, when the routine is entered again.

## constants.h

Each application has its own `constants.h`, written by the export script
(`training_scripts/common/syntzula_hw.py`, function `constants_h`):

| Constant | Meaning |
|---|---|
| `CHANNELS` | Encoding channels (`ENCODING_CHANNELS`) |
| `INPUT_CHANNELS` | Network inputs (`SNN_INPUT_CHANNELS`) |
| `NEURON_1..4`, `LAYERS` | Topology |
| `OUTPUTS` | Real outputs sent on the UART (sEMG) |
| `VOLTAGE_DECAY_1..4`, `THRESHOLD_1..4` | Neuron parameters per layer |
| `TIME` | Timer compare value |
| `ENCODING_TYPE` | 0 = delta modulation, 1 = spike detection |
| `SAMPLE_BYTES`, `SAMPLES_PER_STEP` | Bytes per sample and samples per inference (iEEG) |
| `WEIGHT_DEPTH` | Bytes per weight lane in the flash: 8192 |
| `WEIGHT_1_ADDR` … `SAMPLE_ADDR` | Flash layout: four weight lanes from 1 MiB (`0x100000`), then the samples |

## Adding an application

1. Create `firmware/applications/<NAME>/` with `main.c` and `constants.h`. Start from the
   application with the same encoding.
2. In the top-level Makefile, add `FW_APP_<app> := <NAME>` and the application to the
   selection logic (`APP`, `SIM_APP`, `APP_DEFS`, `MEM2_INIT`).
3. Add the folders `sim/mem/<app>/`, `sim/target/<app>/`, `sim/results/<app>/` and the
   corresponding `` `PATH`` branch in `rtl/define.v`.
4. Generate the flash, the encoding preload file and the reference outputs with the export
   script. See [Training](training.md).

---
Previous: [SNN core](snn_core.md) · Next: [Register map](register_map.md) · [Index](README.md)
