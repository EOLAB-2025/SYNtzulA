# Known limitations

## Future Possible Improvements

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
   bytes of data and a 768-byte stack. A smaller macro would save area and power.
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

## Limitations

Points to be aware of when using or extending the design. Each one gives the file where the
behaviour comes from.

### Hardware

- **Encoding memory 2 cannot be written on the chip.** The deltas (delta modulation) and the
  initial thresholds (spike detection) are in encoding memory 2. Neither the processor nor the
  SPI can write it: its contents come only from the preload file in simulation
  (`MEM2_INIT_FILE` in `rtl/syntzulu_common/encoding_slot.sv`; in the netlist simulations the
  testbench loads it into the memory model). On silicon the deltas are undefined. The spike detection thresholds are undefined until
  the first update, 8192 samples after the start.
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

### Flow and verification

- **Timing is closed at the typical corner only**, with small hold margins (worst hold slack
  0.21 ns on the dual core, 0.14 ns on the quad core). The slow and fast corners were not
  analysed. See [Physical design](physical_design.md#configurations).
- **ORFS needs local changes** for both configurations. See
  [Physical design](physical_design.md#required-changes-to-openroad-flow-scripts).
- **`tools/gen_genus_power.py` has default paths for the author's machine.** Set `ORFS_RESULTS` and
  `PLATFORM_LIB`, or pass the options.
- **The flash images in the repository come from the synthetic example**
  (`training_scripts/synthetic_demo.py`), not from the sEMG and iEEG trainings. The real training
  scripts do not export SYNtzulA files; see [Training](training.md#from-your-own-trained-network).

---
Previous: [Physical design](physical_design.md) · [Index](README.md)
