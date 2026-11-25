# Training scripts

From a dataset to the files used by the chip simulation.

| Folder / file | What it is |
|---|---|
| `synthetic_demo.py` | Complete example on synthetic data: data → encoding → one-epoch training → export → files for the simulation. Needs no external dataset. Start here. |
| `iEEG/` | Training of the network for neural decoding (cursor velocity from intracortical recordings). The dataset is already encoded as spikes. |
| `sEMG/` | Training of the network for gesture recognition from surface EMG, from the SYNtzulu repository. |
| `common/syntzula_hw.py` | Bit-accurate Python models of the chip (delta modulation, spike detection, integer SNN) and the writers of the simulation files. Needs only numpy. |
| `common/check_sim_files.py` | Checks that the simulation files of the repository are consistent with those models. |

## The synthetic example

```bash
cd training_scripts
python3 synthetic_demo.py sEMG      # or IEEG
```

| Argument | Encoding | Samples | Inferences |
|---|---|---|---|
| `sEMG` | delta modulation | 8 bit | one per sample |
| `IEEG` | spike detection | 16 bit | one every 10 samples |

It needs `numpy` and `torch`; with `matplotlib` it also saves three plots. The training takes about half a minute on a CPU.

The training already uses the arithmetic of the chip (8-bit weights, truncated decay), so the trained network and the integer model of the chip produce exactly the same outputs: the script prints the maximum difference, which must be 0.

The files are written in `training_scripts/out/synthetic_<APP>/` and then copied to their place, replacing those of the selected application (add `--no-install` to skip the copy):

| File | Destination |
|---|---|
| `flash_dual_core.txt`, `flash_quad_core.txt` | `sim/mem/<app>/` |
| `delta.txt` (sEMG) or `thr.txt` (iEEG) | `sim/mem/<app>/` |
| `snn_inference.txt`, `snn_inference_xy.txt`, `encoded_input.txt` | `sim/target/<app>/` |
| `constants.h` | `firmware/applications/<APP>/` |

Then, from the root of the repository, run `make simulate_dual_core` (sEMG) or `make simulate_dual_core IEEG`: the inferences printed by the testbench must match `sim/target/<app>/snn_inference.txt`. To go back to the original files: `git checkout sim firmware`.

## Checking the models

```bash
cd training_scripts/common
python3 check_sim_files.py
```

For each application it rebuilds weights and samples from the flash file, runs the encoding and the integer network, and compares the result with the expected outputs in `sim/target`. It also rewrites the flash (dual and quad core) and `constants.h` and checks that they are identical to those in the repository.

## Hardware limits

The exporter checks them and reads the parameters from `rtl/define.v`:

- network inputs: multiple of 4, at most `INPUT_SPIKE_1` (128);
- neurons per layer: multiple of 4, at most 128; total multiple of 8 (dual core) or 16 (quad core);
- 4 layers; weights on 8 bits; all the weights must fit in 4096 memory words;
- samples on 8 bits (delta modulation, at most 64 channels) or 16 bits (spike detection, at most 128 channels);
- potential on `POTENTIAL_WIDTH` bits.
