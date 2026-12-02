# Training

Steps 1–2 of the [deployment flow](deployment_flow.md): from a network to the files that the
simulation and the firmware read. All the files of an application come from one export
function, so the chip, the firmware and the reference outputs always agree.

The scripts are in `training_scripts/`:

| Folder / file | What it is |
|---|---|
| `synthetic_demo.py` | Complete example on synthetic data, from the data to the installed files. Needs no dataset. |
| `common/syntzula_hw.py` | Bit-accurate Python models of the chip and the writers of all the files. Needs only numpy. |
| `common/check_sim_files.py` | Checks that the files in the repository agree with the models |
| `sEMG/`, `iEEG/` | Floating-point training of the two original applications (see their READMEs) |

## Quick test: `synthetic_demo.py`

```bash
cd training_scripts
python3 synthetic_demo.py sEMG        # or IEEG
python3 synthetic_demo.py sEMG --no-install
```

It needs `numpy` and `torch`; with `matplotlib` it also saves three plots. It takes about half a
minute on a CPU and goes through the whole flow:

1. **Data.** Two slow random signals are the quantities to estimate. Each channel depends on a
   random combination of them: noise with a varying amplitude for sEMG (8-bit samples), noise
   with peaks at a varying rate for iEEG (16-bit samples).
2. **Encoding.** The samples go through the Python model of the chip encoding (delta
   modulation or spike detection).
3. **Training.** One epoch of a 4-layer LIF network that already uses the chip arithmetic
   (8-bit weights, truncated decay). The trained network and the integer model of the chip give
   exactly the same outputs: the script prints the maximum difference, which must be 0.
4. **Export.** 300 inference steps are exported. The start is chosen so that the output becomes
   non-zero as early as possible, because the first inferences after reset are always zero.
5. **Installation.** The files are written to `training_scripts/out/synthetic_<APP>/` and copied
   to their places, replacing those of the application. `--no-install` skips the copy.

Then run `make simulate_dual_core` (or `simulate_quad_core`, with `IEEG` for the iEEG
application) from the repository root. To go back to the files in the repository:
`git checkout sim firmware`.

The network size and the training settings are at the top of the script (`CHANNELS`, `HIDDEN`,
`N_OUT`, `TRAIN_STEPS`, `EXPORT_STEPS`, ...).

## Networks ready to run

The files in the repository come from `synthetic_demo.py`. Both applications run on both
variants (dual and quad core) without changes:

| | sEMG | iEEG |
|---|---|---|
| Encoding | delta modulation | spike detection |
| Samples | 8 bit, 16 channels | 16 bit, 23 channels (24 in the hardware: one padding channel, always zero) |
| Network inputs | 32 (an up and a down spike per channel) | 24 |
| Topology | 32 → 32 → 32 → 16 → 16 | 24 → 64 → 128 → 64 → 16 |
| Real outputs | 2 (padded to 16 with zero-weight neurons) | 2 (same) |
| Inferences | one per sample | one every 10 samples |
| Weight memory used (dual core) | 352 of 4096 words | 2368 of 4096 words |
| Exported steps | 300 (300 samples) | 300 (3000 samples) |

Hidden layers: decay `4096 - 410`, threshold 64. Output layer: decay `4096 - 205`, no spikes
(threshold `0x7FFFFFFF`).

## Generated files

`<app>` is `emg` or `ieeg`; `<APP>` is `sEMG` or `IEEG`.

| File | Installed in | Read by |
|---|---|---|
| `flash_dual_core.txt`, `flash_quad_core.txt` | `sim/mem/<app>/` | SPI flash model of the testbench |
| `delta.txt` (sEMG) or `thr.txt` (iEEG) | `sim/mem/<app>/` | Preload of encoding memory 2 |
| `constants.h` | `firmware/applications/<APP>/` | Firmware |
| `snn_inference.txt` | `sim/target/<app>/` | Testbench: check of every inference |
| `snn_inference_xy.txt` | `sim/target/<app>/` | `check_sim_files.py` |
| `encoded_input.txt` | `sim/target/<app>/` | Reference for the encoding output |

### Flash images

Text files with 16 hexadecimal bytes per line. The first byte is at flash address `0x100000`
(`WEIGHT_1_ADDR`).

```
0x100000  weight lane 1   8192 bytes   (512 lines)
0x102000  weight lane 2   8192 bytes
0x104000  weight lane 3   8192 bytes
0x106000  weight lane 4   8192 bytes
0x108000  samples         one sample after the other, channel 0 first
```

- Each lane holds 16 bits of every weight-memory word; the order of the weights in a word is
  described in [SNN core](snn_core.md#weight-memory). The dual and quad images hold the same
  weights in a different order. The quad image is written only when the total number of
  neurons is a multiple of 16.
- Samples: one byte per channel (sEMG) or two bytes per channel, most significant first (iEEG).

### Encoding preload

One hexadecimal value per line, one line per channel: the delta of each channel (sEMG) or the
initial threshold of each channel (iEEG). Encoding memory 2 cannot be written by the processor,
so the simulation preloads it from this file (see [Known limitations](known_limitations.md)).

### `constants.h`

Topology, decays, thresholds, timer period, encoding type and flash layout of the application.
Everything in the firmware that depends on the network is here, so a new network needs no change to `main.c`.
The constants are listed in [Firmware](firmware.md#constantsh).

### Reference outputs

- `snn_inference.txt`: the potential of output neuron 0, one decimal value per inference. The
  first 3 outputs of the model (the transient of the 4-layer pipeline) are left out, so the file
  has 297 lines for 300 steps.
- `snn_inference_xy.txt`: the potentials of output neurons 0 and 1, two values per line.
- `encoded_input.txt`: the network input spikes, one line per step, in groups of 4 inputs
  written as 4 binary digits (first input of the group in the leftmost bit).

## The bit-accurate model

`training_scripts/common/syntzula_hw.py`:

| Function | Purpose |
|---|---|
| `delta_modulation`, `spike_detection` | Encoding models, identical to the RTL |
| `snn_int` | Integer network model, identical to the RTL |
| `check_topology` | Checks the hardware limits (see [SNN core](snn_core.md#limits)) |
| `weights_to_flash`, `samples_to_flash`, `dual_to_quad` | Flash images |
| `constants_h` | Firmware constants |
| `export(app, weights, decay, threshold, raw, enc_init, out_dir, outputs=None)` | Runs encoding and network on the samples and writes all the files into `out_dir` |
| `install(app, out_dir)` | Copies the files to their places in the repository |

The hardware parameters (maximum inputs, potential width, ...) are read from `rtl/define.v`.

## From your own trained network

The sEMG and iEEG training scripts (`training_scripts/sEMG`, `training_scripts/iEEG`) train
floating-point networks. They do not export SYNtzulA files. To run your own network on the chip:

1. Convert it to the chip format: 4 layers; 8-bit signed integer weights; per-layer decay as an
   integer `d` with `VOLTAGE_DECAY = 4096 - d`; integer thresholds; the output layer with
   threshold `0x7FFFFFFF`.
2. Pad the layers to meet the limits (multiples of 4, total neurons a multiple of 16 for the quad core).
3. Call `syntzula_hw.export(...)` with the raw samples and the encoding initial values (deltas
   for sEMG, thresholds for iEEG), then `syntzula_hw.install(...)`.
4. Run the simulation and check that it matches the reference outputs.

`synthetic_demo.py` shows each of these steps. If the network does not fit the limits, see
[Deployment flow](deployment_flow.md#does-the-network-fit).

## Checking the files

```bash
cd training_scripts/common
python3 check_sim_files.py            # both applications; or pass sEMG / IEEG
```

It rebuilds weights and samples from the flash images, runs the models, and checks that
the reference outputs, the flash images and `constants.h` in the repository are consistent.

## Tools for flash images

| Script | Use |
|---|---|
| `tools/flash_dual_to_quad.py <dual> <quad> <inputs> <N1> <N2> <N3> <N4>` | Converts a dual-core flash image into the quad-core one |
| `tools/relayout_flash.py [--quad] <in> <out> <inputs> <N1> <N2> <N3> <N4>` | Converts a flash image from the old fixed-size layout (one fixed block per layer) to the compact layout |

---
Previous: [Deployment flow](deployment_flow.md) · Next: [Architecture](architecture.md) · [Index](README.md)
