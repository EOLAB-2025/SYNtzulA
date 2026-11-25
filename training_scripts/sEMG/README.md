# sEMG Training Script

Training pipeline of the spiking neural network used for gesture recognition from surface EMG.

## Contents

- **`semg_syntzulu_demo.ipynb`** — training notebook, written for Google Colab. It loads the sEMG recordings, encodes them with delta modulation, trains the SNN with [lava-dl](https://github.com/lava-nc/lava-dl) (release 0.2.0) and saves the trained network.
- **`semg_syntzulu_demo.py`** — the same notebook exported as a Python script.

Both files are copied unchanged from the SYNtzulu repository (https://github.com/gianlucaleone/SYNtzulu, folder `python/`, MIT License).

## Dataset

The example uses the file `S1_E1_A1.mat` of the **Ninapro DB5** dataset (archive `s1.zip`), available from the Ninapro website. It is not included here.

## Note on the hardware files

SYNtzulu also provides `syntzulu_hw_file_generator`, which turns the trained network into the files for simulation. It is **not** copied here because it targets a different weight memory layout: it pads inputs and neurons to powers of two and stores each layer in a fixed-size region, while SYNtzulA stores the layers one after the other with no padding (and has a quad core variant). The files for SYNtzulA must be generated with the export flow of this repository.
