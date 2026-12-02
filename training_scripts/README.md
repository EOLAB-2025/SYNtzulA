# Training scripts

From a dataset to the files used by the chip simulation. The full description (the synthetic
example, the networks in the repository, the generated files, how to export your own network)
is in [docs/training.md](../docs/training.md).

| Folder / file | What it is |
|---|---|
| `synthetic_demo.py` | Complete example on synthetic data: data → encoding → one-epoch training → export → files for the simulation. Needs no external dataset. Start here. |
| `iEEG/` | Training of the network for neural decoding (cursor velocity from intracortical recordings). The dataset is already encoded as spikes. |
| `sEMG/` | Training of the network for gesture recognition from surface EMG, from the SYNtzulu repository. |
| `common/syntzula_hw.py` | Bit-accurate Python models of the chip (delta modulation, spike detection, integer SNN) and the writers of the simulation files. Needs only numpy. |
| `common/check_sim_files.py` | Checks that the simulation files of the repository are consistent with those models. |

```bash
python3 synthetic_demo.py sEMG      # or IEEG; --no-install keeps the files in out/
```
