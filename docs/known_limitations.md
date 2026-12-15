# Known limitations

The page has four parts, from the most to the least serious:

1. [Tapeout blockers](#1-tapeout-blockers): problems that prevent the fabrication of a working chip.
2. [Flow and verification](#2-flow-and-verification): checks that are missing or incomplete.
3. [Future possible improvements](#3-future-possible-improvements): changes that are planned or worth trying.
4. [Usage limits](#4-usage-limits): limits of the hardware as it is, to know when using or extending it.

Each point gives the file where the behaviour comes from.

## 1. Tapeout blockers

The layouts close without routing or timing violations, but the design is **not ready for
tapeout**. The points below must be solved first.

### Memories that are not initialised

On silicon the contents of an SRAM at power-up are undefined. The behavioural models used in
the simulations clear every memory at time 0 (`rtl/behavioural_ihp/RM_IHPSG13_1P_core_behavioral_bm_bist.v`
and `RM_IHPSG13_2P_core_behavioral_bm_bist.v`), so neither the RTL nor the post-layout
simulations show the effects described here.

- **Encoding memory 2 cannot be written on the chip.** It holds the deltas (delta modulation)
  and the thresholds (spike detection). Neither the processor nor the SPI can write it: its
  contents come only from the preload file in simulation (`MEM2_INIT_FILE` in
  `rtl/syntzulu_common/encoding_slot.sv`; in the netlist simulations the testbench loads it
  into the memory model).
  - *Delta modulation*: the deltas are undefined and never change, so the encoding does not
    work. This needs an RTL change: a write port for the processor, or the deltas in registers.
  - *Spike detection*: the thresholds are undefined until the first update, 8192 samples after
    the start (about 0.7 s at 12.2 kHz), then the hardware computes them. In that interval the
    spikes are meaningless and cannot be masked, because the `detect` input is tied to 1 in
    `rtl/servant/service_ihp.v`. The refractory counters and the threshold accumulators in the
    same word recover by themselves.
- **The neuron state memories are never cleared.** The membrane potentials are in the
  `RM_IHPSG13_2P_256x32` macros (`rtl/syntzulu_common/bram_fifo.sv`) and no reset or clear
  reaches them: on silicon every neuron starts from a random 32-bit potential. The initial
  value fades with the decay: with the decays of the two applications (about 0.90 and 0.95 per
  inference) it takes a few hundred inferences, and with decay 4096 (no decay) it never fades.
  The first outputs are therefore wrong. A possible fix without RTL changes is a first
  inference with decay 0 on all the layers, which rewrites every word in use; it has not been
  verified.
- **Encoding memory 1** (previous sample or filter values) also starts undefined, but it is
  rewritten within two samples. Only the spikes of the first samples are affected.

The processor RAM (loaded by the bootloader through the UART; the boot ROM is logic, in
`rtl/memorie_ihp/rom_boot.v`), the weight memories (loaded from the flash), the input buffer
and the spike memories are written before they are read, so they are not affected.

### Other hardware problems

- **Byte and halfword stores overwrite the whole word.** After the boot the write mask of the
  processor RAM is always all ones (`bm_ram` in `rtl/memorie_ihp/ihp_ram_boot.v`), so `sb` and
  `sh` write the 32 bits of the word. The firmware must use only word stores on the RAM; the
  `memset` and `memcpy` of the C library use `sb`.
- **`spi_clk` and `wb_clk` come from two pads and are assumed synchronous**, with aligned
  edges. Any skew between them on the board is taken from the hold margin of the paths
  between the two domains (0.45 ns on the dual core), and the constraints have no I/O delays.
- **The reset pad has no synchroniser.** `wb_rst` goes from the pad to the synchronous resets
  directly (`rtl/servant/service_ihp_chip.v`).
- **The timer signals cross to the processor clock without a synchroniser.** The timer runs
  on `timer_clk`, asynchronous to `wb_clk`. Only the wake-up toggle (`timer_tick`) goes through
  a synchroniser, in `rtl/servant/clock_gating.v`. The interrupt level (`timer_irq`) is sampled
  by the processor directly (`i_mtip` in `rtl/serv/serv_csr.v`), and so are the reads of the
  counter (`mtime`). The `buttons` inputs are also read without a synchroniser
  (`rtl/servant/servant_gpio.v`).
- **Asynchronous resets driven by combinational logic** in `rtl/servant/servant_slow_timer_new.v`.
  The counter of the timer is cleared asynchronously by the decode of the bus write (`wr_en`),
  and the wake-up toggle by `wb_rst || rst_processor`, where `rst_processor` is another bus
  decode (`rtl/servant/accelerator_if.v`). In the final netlist these are the asynchronous
  reset pins of the `mtime` flip-flops. A glitch of the decode clears the counter or the
  toggle, which shifts a sampling period or gives a spurious wake-up.
- **The SPI outputs have no reset value.** In `rtl/servant/spi_master.v` the reset acts on the
  state only: `o_flash_ss`, `o_flash_sck` and `o_flash_mosi` are undefined while the reset is
  held and take their idle values at the first clock cycle after it.

## 2. Flow and verification

- **Timing is closed at the typical corner only**, with small hold margins (worst hold slack
  0.21 ns on the dual core, 0.14 ns on the quad core). The slow and fast corners were not
  analysed. See [Physical design](physical_design.md#configurations).
- **Library files.** The `RM_IHPSG13_2P_256x32` macro has the typical-corner liberty only, and
  the liberty files of the `RM_IHPSG13_1P_*` macros were corrected by hand. See
  [Physical design](physical_design.md#required-changes-to-openroad-flow-scripts).
- **No physical sign-off.** The repository has no DRC, LVS, antenna, metal fill or seal ring
  step and no result of them. The PDN check is disabled (`POST_PDN_TCL`) and there is no IR
  drop analysis.
- **The post-layout simulations are functional only.** The testbench does not annotate the
  SDF delays.
- **The simulations start from cleared memories** (see
  [Memories that are not initialised](#memories-that-are-not-initialised)). The memory models
  should start from X or from random values, at least as an option.
- **No test structures.** There is no scan chain and the BIST ports of the SRAM macros are
  tied to 0.
- **ORFS needs local changes** for both configurations. See
  [Physical design](physical_design.md#required-changes-to-openroad-flow-scripts).
- **`tools/gen_genus_power.py` has default paths for the author's machine.** Set `ORFS_RESULTS` and
  `PLATFORM_LIB`, or pass the options.
- **The flash images in the repository come from the synthetic example**
  (`training_scripts/synthetic_demo.py`), not from the sEMG and iEEG trainings. The real training
  scripts do not export SYNtzulA files; see [Training](training.md#from-your-own-trained-network).

## 3. Future possible improvements

Changes that are planned or worth trying. None of them is implemented.

1. **Weight memory banking.** The weights are in a few large macros (2 × 2048 × 64 on the dual
   core, 4 × 1024 × 64 on the quad core), and every read activates a whole macro. Splitting
   them into several smaller banks, with only the addressed bank enabled and clocked, would
   reduce the power of each read, which is the main activity during an inference.
2. **Smaller neuron state memories.** Part of the `RM_IHPSG13_2P_256x32` macros is never used:
   the quad core uses 128 of the 256 words of each one. They should be replaced with smaller
   macros of the right depth, not just left partly empty.
3. **Smaller processor RAM.** The RAM is an 8 KB macro (`RM_IHPSG13_1P_1024x64`), while the
   linker script reserves about 3 KB of it (code up to `0x8FE`, data and stack up to `0xC2F`)
   and the applications fill less: about 1.6 KB of code for sEMG and 1.3 KB for iEEG, a few
   bytes of data and a 768-byte stack. Only 32 of the 64 bits of each word are connected
   (`rtl/memorie_ihp/ihp_ram_boot.v`), so the usable size is 4 KB. A smaller macro would save
   area and power.
4. **More parallelism and a scalable architecture.** The number of cores is fixed by the
   variant (2 or 4), and each variant has its own weight memory and its own files. The number
   of cores should become a parameter, so that the same RTL gives larger configurations.
5. **More encodings.** Only delta modulation and spike detection are available. Other schemes
   could be added to the front-end, for example those reviewed in *A toolbox for neuromorphic
   perception in robotics*:
   - temporal coding: temporal-based representation (TBR), step-forward (SF), moving window (MW);
   - rate coding: Hough spike algorithm (HSA), threshold Hough (T-HSA), Ben's spike algorithm (BSA);
   - population coding: position coding, Gaussian receptive fields (GRF).

   SF and MW are the closest to the existing delta modulation: both compare the sample with a
   baseline and a threshold, so they could reuse most of its datapath.
6. **Sample loading in hardware.** At every timer period the processor wakes up only to start
   the SPI transfer of the next sample, and the command is always the same (see
   [Architecture](architecture.md#one-sampling-period)). A small hardware sequencer started by
   the timer could send it and advance the flash address, so the processor would wake up only
   when the inference is ready. This removes the time and the energy that the bit-serial
   processor spends in the interrupt routine before the transfer starts.
7. **ASIC flow.** Experiments to improve the timing and reduce the power (see
   [Physical design](physical_design.md)):
   - **Clock period sweep.** `wb_clk` is constrained at 125 MHz while the chip runs at
     22.5 MHz. A constraint closer to the real frequency lets the tools use smaller cells and
     fewer buffers; sweeping the period shows where the power stops decreasing.
   - **Power recovery.** Enable the power recovery step of the resizer (`RECOVER_POWER` in
     ORFS), which downsizes the cells on the paths with positive slack, and reduce
     `SETUP_SLACK_MARGIN` (now 1 ns).
   - **Area-oriented synthesis.** Compare the current speed-oriented ABC script with an
     area-oriented one, now that the timing margin is large.
   - **Balanced `spi_clk` and `wb_clk` trees.** The two clocks come from two pads and their
     trees are not balanced with each other, which costs several hundred hold buffers.
     Generating `spi_clk` and `wb_clk` from one pad, or balancing the two trees in CTS, would
     remove most of them and the `SPI_TO_WB_HOLD_EXTRA` step.
   - **Clock tree settings.** Try different CTS buffer lists and cluster sizes, and place the
     clock gates closer to the root so that a longer part of each tree stops when its block
     is idle.
   - **Floorplan and macro placement.** The die is dominated by the macros and the wires
     between them are long. Try other macro arrangements and place densities to shorten
     them; improvements 1 to 3 also make the floorplan smaller.
   - **Multi-corner closure.** Analyse and repair the slow and fast corners, not only the
     typical one, to check that the hold margins are real.
   - **Parameter search.** Use the ORFS AutoTuner to explore place density, CTS and routing
     settings automatically, with power and worst slack as the metrics.

## 4. Usage limits

These do not prevent the fabrication: they are limits of the hardware as it is.

- **The firmware must be uploaded after every reset.** The processor RAM is volatile and the
  reset brings the chip back to the bootloader, which waits for the firmware on the UART
  (see [Firmware](firmware.md)). The chip cannot start without a host.
- **`ENCODING_BYPASS` has no effect.** The bypass input of the network is tied to 0 in
  `rtl/servant/service_ihp.v`.
- **The spike detection settings have small maxima**: refractory period and bin size up to 16
  samples, threshold gain up to 15 (`SD_*_ADDR` registers). Larger values need new
  `REF_PERIOD` / `MAX_BIN` parameters and a new synthesis.
- **No hardware checks on the configuration.** Channel and neuron counts must be multiples of
  4, and the weights must fit in the weight memory (see [SNN core](snn_core.md#limits)). Wrong
  values give wrong results without any error.
- **Decay values above 4096** are not supported: the decay register is treated as signed in
  the multiplier, and the product can overflow.
- **The membrane potential wraps on overflow**: there is no saturation.
- **No interrupt from the network.** The processor either polls `VALID_INFERENCE` or sleeps
  with `GATE_CPU`, which wakes it up when the inference is ready.
- **The quad core uses half of each neuron state memory** (128 of 256 words).
- `NEURON_5_ADDR` … `NEURON_8_ADDR` exist in `peripherals.h` but not in the hardware.

---
Previous: [Physical design](physical_design.md) · [Index](README.md)
