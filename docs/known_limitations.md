# Known limitations

Points to be aware of when using or extending the design. Each one gives the file where the
behaviour comes from.

## Hardware

- **Encoding memory 2 cannot be written on the chip.** The deltas (delta modulation) and the
  initial thresholds (spike detection) are in encoding memory 2. Neither the processor nor the
  SPI can write it: its contents come only from the preload file in simulation
  (`MEM2_INIT_FILE` in `rtl/syntzulu_common/encoding_slot.sv`; the netlist targets inject it with
  `sed`). On silicon the deltas are undefined. The spike detection thresholds are undefined until
  the first update, 8192 samples after the start.
- **`enb_debug` must be tied high.** This pad enables the boot ROM and the processor RAM
  (`rtl/memorie_ihp/ihp_ram_boot.v`) and the reads of the input buffer (`input_buffer.sv`). With
  the pad low the processor cannot fetch instructions.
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

## Flow and verification

- **The dual-core layout has 4 hold violations** (worst hold slack -0.10 ns) in the current
  run. The quad core closed timing with no violations. See
  [Physical design](physical_design.md#configurations).
- **ORFS needs local changes** for both configurations. See
  [Physical design](physical_design.md#required-changes-to-openroad-flow-scripts).
- **`tools/gen_genus_power.py` has default paths for the author's machine.** Set `ORFS_RESULTS` and
  `PLATFORM_LIB`, or pass the options.
- **The flash images in the repository come from the synthetic example**
  (`training_scripts/synthetic_demo.py`), not from the sEMG and iEEG trainings. The real training
  scripts do not export SYNtzulA files; see [Training](training.md#from-your-own-trained-network).

---
Previous: [Physical design](physical_design.md) · [Index](README.md)
