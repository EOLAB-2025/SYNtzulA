#!/usr/bin/env python3
"""SYNtzulA: complete example with synthetic data.

It goes through the whole flow that leads from a dataset to the files used by the chip simulation,
using data generated in here: no external dataset is needed.

  1. synthetic data   raw samples, like those the chip reads from the flash
  2. encoding         the Python model of the chip encoding
  3. training         a small spiking network, trained for a single epoch (half a minute on a CPU)
  4. export           integer weights, decays, thresholds, samples and expected outputs
  5. installation     the files are copied to where the testbench and the firmware read them

Usage:
    python3 synthetic_demo.py sEMG        delta modulation, 8-bit samples, one inference per sample
    python3 synthetic_demo.py IEEG        spike detection, 16-bit samples, one inference every SD_BIN samples
    python3 synthetic_demo.py sEMG --no-install      generates the files without copying them to sim/ and firmware/
    python3 synthetic_demo.py IEEG --channels=38     number of real channels of the sensor (default: 16 sEMG, 23 IEEG)
    python3 synthetic_demo.py IEEG --no-train        no training: random weights, quantized and exported as they are
                                                     (enough to exercise the chip; the outputs estimate nothing)

With no arguments it uses the value of APP written below.
numpy and torch are needed; matplotlib is optional (it saves the plots in out/synthetic_<APP>/).
"""

#======================================================================================
# Settings
#======================================================================================
# APP selects the application, and with it the encoding. It can also be passed as the first
# argument on the command line.

import sys
APP = 'IEEG'            # 'sEMG' = delta modulation, 'IEEG' = spike detection
if len(sys.argv) > 1 and not sys.argv[1].startswith('-'):
    APP = sys.argv[1]
assert APP in ('sEMG', 'IEEG'), "unknown application: use sEMG or IEEG"





CHANNELS_USED = 16 if APP == 'sEMG' else 23   # real channels of the sensor
for arg in sys.argv[1:]:
    if arg.startswith('--channels='):
        CHANNELS_USED = int(arg.split('=', 1)[1])
# channels of the encoding: the hardware wants a multiple of 4, so the real channels are padded
# with channels that are always zero (samples at 0: they never generate a spike)
CHANNELS    = -(-CHANNELS_USED // 4) * 4
# neurons of the three hidden layers (multiples of 4). IEEG: the hidden layers of the paper
# (64 -> 128 -> 64 -> 2 outputs), here with 23 channels (24 inputs with the padding).
HIDDEN      = [32, 32, 16] if APP == 'sEMG' else [64, 128, 64]
N_OUT       = 2                             # real outputs of the network
N_OUT_HW    = 16                            # neurons of the last layer in the hardware (real outputs + zeros)

# Settings written by the firmware in the registers of the chip (None = reset value of the register).
# IEEG: the values of the paper. Threshold gain 5, refractory period and bin of 12 samples
# (about 1 ms at 12.2 kHz), reset of the neurons by subtraction of the threshold.
SD_GAIN     = None if APP == 'sEMG' else 5     # spike detection: spike if e > SD_GAIN * threshold
SD_REF      = None if APP == 'sEMG' else 12    # spike detection: refractory period in samples
SD_BIN      = None if APP == 'sEMG' else 12    # spike detection: samples per bin, i.e. per inference
RESET_SUB   = 0    if APP == 'sEMG' else 1     # neurons after a spike: 0 = to zero, 1 = threshold subtracted


TRAIN_STEPS  = 10000    # steps (inferences) used for the training
EXPORT_STEPS = 300      # steps exported for the chip simulation
SEARCH_STEPS = 1500     # extra steps generated, among which the start of the exported data is chosen
FIRST_WINDOW = 8        # initial inferences looked at to choose the start
EPOCHS       = 1        # a single epoch
SEED         = 1

TRAIN   = '--no-train' not in sys.argv     # False: the network keeps its random initial weights
if not TRAIN:
    TRAIN_STEPS = 1000  # the data are only used to compute the initial thresholds of the encoding
INSTALL = '--no-install' not in sys.argv   # copies the generated files to sim/ and firmware/ (overwrites those of the application)

import os
import numpy as np
import torch
try:
    import matplotlib
    matplotlib.use('Agg')                    # plots to file, without windows
    import matplotlib.pyplot as plt
except ImportError:
    plt = None                               # without matplotlib the plots are skipped

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, 'common'))
import syntzula_hw as hw_lib

hw = hw_lib.hw_params()
# the settings chosen above replace the reset values of the registers
for key, val in (('SD_THR_GAIN', SD_GAIN), ('SD_REF_PERIOD', SD_REF), ('SD_RATIO', SD_BIN), ('NEURON_RESET', RESET_SUB)):
    if val is not None:
        hw[key] = val
cfg = hw_lib.APPS[APP]
RATIO = hw['SD_RATIO'] if cfg['encoding'] == 'spike_detection' else 1   # samples per inference
N_IN = 2 * CHANNELS if cfg['encoding'] == 'delta_modulation' else CHANNELS
OUT_DIR = os.path.join(HERE, 'out', 'synthetic_' + APP)
os.makedirs(OUT_DIR, exist_ok=True)

def save_plot(name):
    plt.tight_layout()
    plt.savefig(os.path.join(OUT_DIR, name), dpi=110)
    plt.close('all')

rng = np.random.default_rng(SEED)
torch.manual_seed(SEED)
print(f"{APP}: {cfg['encoding']}, {CHANNELS_USED} channels ({CHANNELS} in the hardware) -> {N_IN} network inputs, "
      f"potential on {hw['POTENTIAL_WIDTH']} bits")
if N_OUT_HW != hw['NEURON_4']:
    print(f"WARNING: the testbench counts the outputs with NEURON_4 of rtl/define.v ({hw['NEURON_4']}): N_OUT_HW should have the same value")

#======================================================================================
# 1. Synthetic data
#======================================================================================
#
# Two slow signals y1(t) and y2(t) act as the quantity to estimate (like the two components of the velocity in the iEEG). Each channel depends on a combination of them:
#
# - sEMG: noise whose amplitude follows the combination, like the envelope of an electromyographic signal. 8-bit samples.
# - IEEG: background noise plus short peaks, the more frequent the higher the combination is, like the spikes of an electrode. 16-bit samples.

def smooth_signal(n, width):
    """Slow random signal, normalized between -1 and 1."""
    x = np.convolve(rng.standard_normal(n + width), np.ones(width) / width, mode='valid')[:n]
    return x / np.abs(x).max()

def make_data(steps):
    """Returns the raw samples (steps * RATIO, CHANNELS) and the two signals to estimate (steps, 2)."""
    y = np.stack([smooth_signal(steps, 60), smooth_signal(steps, 90)], axis=1)
    drive = np.maximum(y @ GAINS.T, 0)                       # (steps, channels), >= 0
    if cfg['encoding'] == 'delta_modulation':
        amp = 6 + 40 * drive                                 # amplitude of the noise
        raw = np.round(amp * rng.standard_normal((steps, CHANNELS)))
        raw = np.clip(raw, -128, 127)
    else:
        raw = rng.integers(-NOISE, NOISE + 1, size=(steps * RATIO, CHANNELS))
        fire = rng.random((steps, CHANNELS)) < np.clip(0.02 + 0.5 * drive, 0, 0.7)
        s, c = np.nonzero(fire)
        raw[s * RATIO + rng.integers(0, RATIO, size=len(s)), c] += PEAK
        raw = np.clip(raw, -32768, 32767)
    raw[:, CHANNELS_USED:] = 0                               # padding channels: always zero
    return raw.astype(np.int64), y

GAINS = rng.uniform(-1, 1, size=(CHANNELS, 2))               # how much each channel depends on y1 and y2
NOISE, PEAK = 20, 600                                        # iEEG: noise +-NOISE, amplitude of the peaks

raw_train, y_train = make_data(TRAIN_STEPS)
raw_test,  y_test  = make_data(EXPORT_STEPS)
print('training samples', raw_train.shape, ' exported samples', raw_test.shape,
      ' values between', raw_train.min(), 'and', raw_train.max())

if plt:
    fig, ax = plt.subplots(2, 1, figsize=(10, 4), sharex=False)
    n = 200 * RATIO
    ax[0].plot(raw_test[:n, :4]); ax[0].set_title('raw samples, first 4 channels'); ax[0].set_xlabel('sample')
    ax[1].plot(y_test[:200]); ax[1].set_title('signals to estimate'); ax[1].set_xlabel('step')
    save_plot('1_dati.png')

#======================================================================================
# 2. Encoding
#======================================================================================
#
# The same encoding as the chip runs here, with the bit-accurate model of syntzula_hw.py. The network is therefore trained exactly on the spikes it will see in the hardware.
#
# The encoding has one parameter per channel, which in the chip is stored in its memory:
#
# - delta modulation: the delta step. Here it is chosen in proportion to the mean amplitude of the channel.
# - spike detection: the initial threshold. The hardware updates it by itself every 8192 samples as the mean amplitude of the filtered signal; here we already start from that value, computed on the training data.

if cfg['encoding'] == 'delta_modulation':
    enc_init = np.clip(np.round(0.8 * np.abs(raw_train).mean(axis=0)), 1, 127).astype(np.int64)
    encode = lambda raw: hw_lib.delta_modulation(raw, enc_init, dw=hw['DM_DW'])
else:
    # mean amplitude of the output of the filter |x[n] - (x[n-1] + x[n-2]) / 2|, as the hardware computes it
    e = np.abs(raw_train[2:] - (raw_train[1:-1] + raw_train[:-2]) // 2)
    enc_init = np.clip(e.mean(axis=0).astype(np.int64), 1, 32767)
    encode = lambda raw: hw_lib.spike_detection(raw, enc_init, dw=hw['SD_DW'], window=hw['SD_WINDOW'],
                                                ref_period=hw['SD_REF_PERIOD'], ratio=RATIO,
                                                gain=hw['SD_THR_GAIN'], ref_max=hw['SD_REF_MAX'])[0]

spk_test  = encode(raw_test)
print('encoding parameter per channel:', enc_init)
if TRAIN:
    spk_train = encode(raw_train)
    print('training spikes', spk_train.shape, ' fraction of active inputs %.3f' % spk_train.mean())

if plt:
    plt.figure(figsize=(10, 3))
    t, c = np.nonzero(spk_test[:200])
    plt.scatter(t, c, s=4); plt.xlabel('step'); plt.ylabel('network input'); plt.title('spikes after the encoding')
    save_plot('2_encoding.png')

#======================================================================================
# 3. Training
#======================================================================================
#
# The network has the same structure as the one in the chip: three layers of LIF neurons and an output layer that integrates without generating spikes.
#
# For each neuron, at every step:
#
# V = beta * V + sum of the weights of the active inputs; if V >= threshold the neuron generates a spike and V goes back to zero
# (RESET_SUB = 0) or the threshold is subtracted from it (RESET_SUB = 1), as selected in the chip by the NEURON_RESET register.
#
# Between a layer and the next one there is one step of delay, as in the hardware. There are no biases.
#
# The training already uses the arithmetic of the chip. In the forward computation the weights are rounded to 8 bits and the decay is truncated as in the hardware; the gradient passes through these roundings as if they were not there (*straight-through*) and through the spike with a surrogate function. In this way the trained network and the one that runs in the chip are the same thing, and there is no loss due to the quantization after the training.
#
# SCALE is the number of integer levels per unit of potential: a weight is worth integer / SCALE and the threshold THR becomes the integer THR * SCALE.

BETA  = [0.90, 0.90, 0.90, 0.95]    # decay of the potential per layer
THR   = 1.0                         # threshold of the hidden layers
SCALE = 64                          # integer levels per unit (power of 2): weights between -127/64 and 127/64

# the hardware computes V = (V * (4096 - d)) >> 12 + stimulus
DECAY = [int(round((1 - b) * 4096)) for b in BETA]

torch.set_default_dtype(torch.float64)     # with 64 bits the integer computations are exact

class SpikeFn(torch.autograd.Function):
    """Step spike, with surrogate derivative (fast sigmoid)."""
    @staticmethod
    def forward(ctx, v):
        ctx.save_for_backward(v)
        return (v >= 0).to(v.dtype)
    @staticmethod
    def backward(ctx, g):
        (v,) = ctx.saved_tensors
        return g / (1 + 10 * v.abs()) ** 2

class SNN(torch.nn.Module):
    def __init__(self, sizes):
        super().__init__()
        self.fc = torch.nn.ModuleList(torch.nn.Linear(a, b, bias=False) for a, b in zip(sizes[:-1], sizes[1:]))
        # without training the weights are drawn twice as large: with the default spread few spikes
        # reach the last layers and the outputs of the chip would hardly move
        gain = 1.0 if TRAIN else 2.0
        for f in self.fc:
            torch.nn.init.normal_(f.weight, std=gain / np.sqrt(f.in_features))

    def weights_int(self, k):
        """Weights of layer k as 8-bit integers."""
        return torch.round(self.fc[k].weight * SCALE).clamp(-127, 127)

    def forward(self, x):
        """x: (batch, steps, inputs). Returns the potential of the output layer (batch, steps, outputs)."""
        B, T, _ = x.shape
        L = len(self.fc)
        # quantized weights in the forward computation, gradient towards the continuous weights
        W = [f.weight + (self.weights_int(k) / SCALE - f.weight).detach() for k, f in enumerate(self.fc)]
        v = [torch.zeros(B, f.out_features) for f in self.fc]
        prev = [torch.zeros(B, f.out_features) for f in self.fc]      # spikes of the previous step
        out = []
        for t in range(T):
            inp = x[:, t]
            new = []
            for k in range(L):
                soft = BETA[k] * v[k]
                hard = torch.trunc(v[k] * SCALE * (4096 - DECAY[k]) / 4096) / SCALE   # truncated decay, like the chip
                v[k] = soft + (hard - soft).detach() + inp @ W[k].T
                if k < L - 1:
                    s = SpikeFn.apply(v[k] - THR)
                    if RESET_SUB:
                        v[k] = v[k] - s.detach() * THR                 # subtraction of the threshold
                    else:
                        v[k] = v[k] * (1 - s)                          # reset to zero
                    new.append(s)
                    inp = prev[k]                                      # the next layer sees the spike at the following step
            prev[:L - 1] = new
            out.append(v[-1])
        return torch.stack(out, dim=1)

net = SNN([N_IN] + HIDDEN + [N_OUT])

WINDOW, BATCH = 100, 32                  # windows of 100 steps, one for each starting step
if TRAIN:
    starts = np.arange(0, TRAIN_STEPS - WINDOW)
    X = torch.tensor(spk_train, dtype=torch.float64)
    Y = torch.tensor(y_train, dtype=torch.float64)
    opt = torch.optim.Adam(net.parameters(), lr=5e-3)
else:
    print('no training (--no-train): the random initial weights are quantized and exported')

for epoch in range(EPOCHS if TRAIN else 0):
    order = rng.permutation(starts)
    losses = []
    for i in range(0, len(order), BATCH):
        idx = order[i:i + BATCH]
        xb = torch.stack([X[s:s + WINDOW] for s in idx])
        yb = torch.stack([Y[s:s + WINDOW] for s in idx])
        loss = torch.nn.functional.mse_loss(net(xb)[:, 30:], yb[:, 30:])   # the first steps are the transient
        opt.zero_grad(); loss.backward(); opt.step()
        losses.append(loss.item())
    print(f'epoch {epoch + 1}: {len(losses)} updates, initial error {np.mean(losses[:10]):.4f}, '
          f'final {np.mean(losses[-10:]):.4f}  (variance of the signal to estimate {y_train.var():.4f})')

#======================================================================================
# 4. Export to the hardware
#======================================================================================
#
# What the chip receives:
#
# - signed 8-bit integer weights, the same ones used in the training;
# - integer thresholds: THR * SCALE;
# - decay: the hardware computes V = (V * (4096 - d)) >> 12 + stimulus, so d = (1 - beta) * 4096;
# - last layer brought to N_OUT_HW neurons by adding neurons with zero weights, because the hardware wants the neurons in multiples of 4;
# - channels brought to a multiple of 4 by adding channels that are always zero, with zero weights.
#
# hw_lib.export redoes encoding and network with the integer models of the chip and writes all the files. The expected outputs are therefore those the chip must produce bit for bit.

w_int = [net.weights_int(k).detach().numpy().astype(np.int64) for k in range(len(net.fc))]
w_int[-1] = np.vstack([w_int[-1], np.zeros((N_OUT_HW - N_OUT, w_int[-1].shape[1]), dtype=np.int64)])
# inputs of the padding channels: they never spike, so their weights were never trained; exported as zero
n_used = 2 * CHANNELS_USED if cfg['encoding'] == 'delta_modulation' else CHANNELS_USED
w_int[0][:, n_used:] = 0
threshold = [int(THR * SCALE)] * len(HIDDEN)

# --- Start of the exported data ---
#
# The chip starts with the potentials at zero and the spikes must cross the hidden layers before moving the output: the first inferences
# are zero and in simulation they tell nothing. Among SEARCH_STEPS new steps, the start chosen is the one where output 1 (the one checked
# by the testbench) becomes non-zero as early as possible, and on a tie the one with the most non-zero inferences among the first FIRST_WINDOW.
# The outputs are computed with the chip model starting from the reset state.

raw_pool, y_pool = make_data(SEARCH_STEPS + EXPORT_STEPS)
LAT = len(w_int) - 1                                  # steps of delay of the model between input and output
thr_all = list(threshold) + [(1 << (hw['POTENTIAL_WIDTH'] - 1)) - 1]
best, best_score = 0, None
for o in range(SEARCH_STEPS):
    spk_o = encode(raw_pool[o * RATIO:(o + FIRST_WINDOW + LAT) * RATIO])
    nz = hw_lib.snn_int(spk_o, w_int, DECAY, thr_all, hw['POTENTIAL_WIDTH'], reset_sub=hw['NEURON_RESET'])[0][-1][LAT:, 0] != 0
    score = (int(np.argmax(nz)) if nz.any() else FIRST_WINDOW, -int(nz.sum()))
    if best_score is None or score < best_score:
        best, best_score = o, score
raw_test = raw_pool[best * RATIO:(best + EXPORT_STEPS) * RATIO]
y_test   = y_pool[best:best + EXPORT_STEPS]
spk_test = encode(raw_test)
print(f'start of the exported data: step {best} of {SEARCH_STEPS}; inferences at zero before the first non-zero one: {best_score[0]}, '
      f'non-zero among the first {FIRST_WINDOW}: {-best_score[1]}')

res = hw_lib.export(APP, w_int, DECAY, threshold, raw_test, enc_init, OUT_DIR, outputs=N_OUT, hw=hw)

print('hardware topology:', ' -> '.join(str(v) for v in res['topology']))
for k in range(len(w_int)):
    print(f'layer {k + 1}: integer weights between {w_int[k].min()} and {w_int[k].max()}, decay {DECAY[k]}'
          + (f', threshold {threshold[k]}' if k < len(threshold) else ', no spikes'))
print(f"exported inferences: {res['steps']} ({res['samples']} samples); input spikes {res['input_spikes']}, "
      f"spikes of the hidden layers {res['layer_spikes']}")
for w in res['warnings']:
    print('WARNING:', w)

# --- Check: trained network and chip model ---
#
# The output potential of the integer model, divided by SCALE, must coincide with that of the trained network: the maximum difference must be zero. The plot also shows how well the output follows the signal to estimate after a single epoch.

with torch.no_grad():
    v_float = net(torch.tensor(spk_test, dtype=torch.float64)[None])[0].numpy()
v_hw = res['v_out'][:, :N_OUT] / SCALE              # chip potential brought back to the scale of the network

print('maximum difference between trained network and chip model:', np.abs(v_float - v_hw).max())
for k in range(N_OUT):
    if TRAIN:
        print(f'output {k + 1}: correlation with the signal to estimate {np.corrcoef(y_test[50:, k], v_hw[50:, k])[0, 1]:.3f}')
    else:
        print(f'output {k + 1}: potential between {v_hw[:, k].min():.2f} and {v_hw[:, k].max():.2f} (random weights: it estimates nothing)')

if plt:
    fig, ax = plt.subplots(N_OUT, 1, figsize=(10, 2.2 * N_OUT), sharex=True)
    for k in range(N_OUT):
        ax[k].plot(y_test[:, k], label='signal to estimate')
        ax[k].plot(v_hw[:, k], label='network output (chip model)')
        ax[k].set_ylabel(f'output {k + 1}')
    ax[0].legend(ncol=2, fontsize=8); ax[-1].set_xlabel('step')
    save_plot('3_uscite.png')

#======================================================================================
# 5. Files for the simulation
#======================================================================================
# The generated files are in out/synthetic_<APP>/ and must be copied here:
#
#   flash_dual_core.txt, flash_quad_core.txt                   weights and samples      sim/mem/<app>/
#   delta.txt or thr.txt                                       encoding parameter       sim/mem/<app>/
#   snn_inference.txt, snn_inference_xy.txt, encoded_input.txt expected outputs         sim/target/<app>/
#   constants.h                                                firmware constants       firmware/applications/<APP>/
#
# Without --no-install they are copied to their place, replacing those of the selected application.
# To go back to the original files: git checkout sim firmware

print('\nfiles generated in', OUT_DIR + ':\n  ', ', '.join(sorted(os.listdir(OUT_DIR))))
if INSTALL:
    for f in hw_lib.install(APP, OUT_DIR):
        print('copied:', f)
    core = ' IEEG' if APP == 'IEEG' else ''
    print(f'\nTo simulate, from the root folder of the repo:  make simulate_dual_core{core}   or   make simulate_quad_core{core}')
    print('The inferences printed by the testbench must match sim/target/' + cfg['sim'] + '/snn_inference.txt')
else:
    print('\nfiles not installed (--no-install): sim/ and firmware/ were not touched')
