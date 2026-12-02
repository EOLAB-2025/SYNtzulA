"""Bit-accurate models of the SYNtzulA hardware and writers of the simulation files.

Only numpy is needed. The path is the same as in the chip:

    raw samples -> encoding (delta modulation or spike detection) -> integer network

and the files produced are those read by the testbench and by the firmware:

    flash_dual_core.txt, flash_quad_core.txt   weights + samples, for the two cores
    delta.txt (sEMG) or thr.txt (iEEG)         initial content of the encoding memory
    constants.h                                firmware constants
    snn_inference.txt, encoded_input.txt       expected outputs

The models are verified against the reference files of the repo by check_sim_files.py.
"""
import os
import re
import sys
import numpy as np

REPO = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))

# ----------------------------------------------------------------------------------
# Applications: name in the firmware, folder in sim/, encoding type
# ----------------------------------------------------------------------------------
APPS = {
    'sEMG': dict(sim='emg',  encoding='delta_modulation', encoding_type=0, init_file='delta.txt'),
    'IEEG': dict(sim='ieeg', encoding='spike_detection',  encoding_type=1, init_file='thr.txt'),
}

# ----------------------------------------------------------------------------------
# Hardware parameters
# ----------------------------------------------------------------------------------
def hw_params(repo=REPO):
    """Parameters of rtl/define.v plus those fixed in the RTL."""
    p = {}
    for m in re.finditer(r'^`define\s+(\w+)\s+(\d+)\s*$', open(os.path.join(repo, 'rtl', 'define.v')).read(), re.M):
        p[m.group(1)] = int(m.group(2))
    p.update(dict(
        MAX_INPUTS=p['INPUT_SPIKE_1'],    # inputs of the SNN and channels of the spike detection
        MAX_NEURONS=128,                  # neurons per layer (MAX_NEURONS in service_ihp.v)
        MAX_LAYERS=4,
        WEIGHT_DEPTH=8192,                # bytes per flash section = 4096 16-bit words
        SD_DW=16, DM_DW=8,                # bits per sample (encoding_slot.sv)
        SD_WINDOW=8192,                   # threshold window (Syntzulu.sv)
        # spike detection settings: runtime registers written by the firmware (SD_THR_GAIN,
        # SD_REF_PERIOD, SD_BIN_SIZE in accelerator_if.v). These are their reset values.
        SD_THR_GAIN=4,                    # spike if e > SD_THR_GAIN * threshold (1..15)
        SD_REF_PERIOD=10,                 # refractory period in samples (1..SD_REF_MAX)
        SD_RATIO=10,                      # samples per bin = per inference (1..SD_BIN_MAX)
        # hardware maxima of the two settings above (REF_PERIOD and MAX_BIN in Syntzulu.sv)
        SD_REF_MAX=16,
        # reset of the neuron after a spike, NEURON_RESET_ADDR register: 0 = to zero (reset value),
        # 1 = subtraction of the threshold
        NEURON_RESET=0,
        SD_BIN_MAX=16,
    ))
    return p


def clogb2(depth):
    """Like the function of the same name in the RTL: number of bits needed to represent depth."""
    n = 0
    while depth > 0:
        depth >>= 1
        n += 1
    return n


def wrap_signed(v, bits):
    """Truncates to 'bits' bits and interprets as two's complement."""
    m = 1 << bits
    v = np.asarray(v, dtype=np.int64) & (m - 1)
    return np.where(v >= (m >> 1), v - m, v)


# ----------------------------------------------------------------------------------
# Encoding: delta modulation (delta_modulator_multichannel_ihp.v + encoding_slot_emg.sv)
# ----------------------------------------------------------------------------------
def delta_modulation(x, delta, dw=8):
    """x: (samples, channels) signed integers on 'dw' bits.  delta: (channels,).

    For each channel the hardware keeps the reconstructed value 'prev' (zero at the start):
        x < prev - delta  -> negative spike, prev = prev - delta
        x > prev + delta  -> positive spike, prev = prev + delta
    Returns (samples, 2*channels) with the network inputs in the order
    channel 0 positive, channel 0 negative, channel 1 positive, channel 1 negative, ...
    One inference per sample.
    """
    x = np.asarray(x, dtype=np.int64)
    n, ch = x.shape
    delta = wrap_signed(np.asarray(delta, dtype=np.int64), dw)
    prev = np.zeros(ch, dtype=np.int64)
    out = np.zeros((n, 2 * ch), dtype=np.uint8)
    for t in range(n):
        lo = wrap_signed(prev - delta, dw)
        hi = wrap_signed(prev + delta, dw)
        neg = x[t] < lo
        pos = ~neg & (x[t] > hi)
        prev = np.where(neg, lo, np.where(pos, hi, prev))
        out[t, 0::2] = pos
        out[t, 1::2] = neg
    return out


# ----------------------------------------------------------------------------------
# Encoding: spike detection (spike_detector_ihp.sv + spike_binning.sv)
# ----------------------------------------------------------------------------------
def spike_detection(x, thr_init, dw=16, window=8192, ref_period=10, ratio=10, gain=4, ref_max=16):
    """x: (samples, channels) signed integers on 'dw' bits.  thr_init: (channels,) initial thresholds.

    For each sample and channel:
        filter    : e = |x[n] - (x[n-1] + x[n-2]) / 2|
        threshold : mean of e over 'window' samples; during the window the previous one applies
        detection : spike if e > gain * threshold and the channel is not in the refractory period
                    (at most one spike every 'ref_period' samples)
    The spikes of 'ratio' consecutive samples are ORed together: one inference every
    'ratio' samples.
    Returns (frames, spikes): (samples // ratio, channels) and (samples, channels).
    """
    x = np.asarray(x, dtype=np.int64)
    n_samples, ch = x.shape
    L = clogb2(window - 1)
    nex_mask = (1 << (dw + L)) - 1
    assert 1 <= gain <= 15 and 1 <= ref_period <= ref_max and ratio >= 1
    ref_mask = (1 << clogb2(ref_max - 1)) - 1   # the counter is sized on the maximum
    dw_mask = (1 << dw) - 1

    d1 = np.zeros(ch, dtype=np.int64)          # x[n-2]
    d2 = np.zeros(ch, dtype=np.int64)          # x[n-1]
    thr = np.asarray(thr_init, dtype=np.int64).copy()
    nex = np.zeros(ch, dtype=np.int64)         # threshold being built
    ref = np.zeros(ch, dtype=np.int64)         # refractory counter
    t = 0                                      # window counter
    last = np.zeros(ch, dtype=bool)
    last[ch - 1] = True

    spikes = np.zeros((n_samples, ch), dtype=np.uint8)
    for n in range(n_samples):
        xn = x[n]
        # filter
        adder = d1 + d2
        mean = np.where(adder < 0, wrap_signed(-(np.abs(adder) >> 1), dw), adder >> 1)
        filtered = wrap_signed(xn - mean, dw)
        enh = np.where(filtered < 0, wrap_signed(-filtered, dw), filtered) & dw_mask
        d1, d2 = d2, xn
        # threshold: the last channel sees the window counter already incremented
        ct = np.where(last, (t + 1) % window, t)
        upd = np.where(ct == 0, enh, (nex + enh) & nex_mask)
        msb = (upd >> (dw + L - 1)) & 1
        shifted = np.where(msb == 1, ((~upd + 1) & nex_mask) >> L, upd >> L) & dw_mask
        thr_new = np.where(ct == window - 1, shifted, thr)
        # detection: uses the threshold that was read, not the one just computed
        over = enh > gain * thr
        spikes[n] = (ref == 0) & over
        ref_upd = np.where(ref == ref_period - 1, 0, (ref + 1) & ref_mask)
        ref = np.where(over | (ref != 0), ref_upd, 0)
        thr, nex = thr_new, upd
        t = (t + 1) % window

    n_frames = n_samples // ratio
    frames = spikes[:n_frames * ratio].reshape(n_frames, ratio, ch).max(axis=1)
    return frames, spikes


# ----------------------------------------------------------------------------------
# Integer network (integrator.sv, snn_lp.sv)
# ----------------------------------------------------------------------------------
def right_shift(x, bits):
    """Right shift of the magnitude, like the hardware (rounds towards zero)."""
    return np.where(x < 0, -((-x) >> bits), x >> bits)


def snn_int(spikes_in, weights, decay, threshold, width=32, reset_sub=0):
    """Integer network as in the hardware.

    spikes_in : (steps, inputs) 0/1
    weights   : list of integer matrices (neurons, inputs), one per layer, 8-bit weights
    decay     : list of integers d; the hardware computes V = (V * (4096 - d)) >> 12 + stimulus
    threshold : list of integer thresholds; spike if V >= threshold, then V goes back to zero
                (reset_sub = 0) or the threshold is subtracted from it (reset_sub = 1).
                The last layer must not generate spikes: threshold = maximum positive value.
    width     : bits of the potential (POTENTIAL_WIDTH)
    Between a layer and the next one there is one step of delay.
    Returns (potentials, spikes, overflow): two lists of matrices (steps, neurons) and
    True if a potential went outside the 'width' bits (the hardware would truncate it).
    """
    steps = spikes_in.shape[0]
    cur = np.asarray(spikes_in, dtype=np.int64)
    volt, spk, overflow = [], [], False
    for k, w in enumerate(weights):
        w = np.asarray(w, dtype=np.int64)
        stim = cur @ w.T
        mult = 4096 - int(decay[k])
        v_old = np.zeros(w.shape[0], dtype=np.int64)
        v = np.zeros((steps, w.shape[0]), dtype=np.int64)
        s = np.zeros((steps, w.shape[0]), dtype=np.int64)
        for t in range(steps):
            full = right_shift(v_old * mult, 12) + stim[t]
            v[t] = wrap_signed(full, width)
            overflow |= bool((v[t] != full).any())
            s[t] = v[t] >= int(threshold[k])
            after = wrap_signed(v[t] - int(threshold[k]), width) if reset_sub else 0
            v_old = np.where(s[t] == 1, after, v[t])
        volt.append(v)
        spk.append(s)
        nxt = np.zeros_like(s)
        nxt[1:] = s[:-1]
        cur = nxt
    return volt, spk, overflow


def spikes_to_groups(spikes):
    """(steps, inputs) -> (steps, inputs/4): groups of 4, first input in bit 3."""
    f = np.asarray(spikes, dtype=np.int64)
    n, ch = f.shape
    g = f.reshape(n, ch // 4, 4)
    return (g[:, :, 0] << 3) | (g[:, :, 1] << 2) | (g[:, :, 2] << 1) | g[:, :, 3]


# ----------------------------------------------------------------------------------
# Check of the topology against the hardware limits
# ----------------------------------------------------------------------------------
def check_topology(topology, hw=None):
    """topology: [inputs, neurons L1, ..., neurons Ln]. Returns the list of warnings."""
    hw = hw or hw_params()
    n_in, neurons = topology[0], topology[1:]
    assert len(neurons) <= hw['MAX_LAYERS'], f"at most {hw['MAX_LAYERS']} layers"
    assert n_in % 4 == 0 and n_in <= hw['MAX_INPUTS'], f"inputs multiple of 4 and <= {hw['MAX_INPUTS']}: {n_in}"
    assert all(n % 4 == 0 and n <= hw['MAX_NEURONS'] for n in neurons), \
        f"neurons per layer multiple of 4 and <= {hw['MAX_NEURONS']}: {neurons}"
    words = sum((topology[l] // 4) * (topology[l + 1] // 2) for l in range(len(neurons)))
    assert words <= hw['WEIGHT_DEPTH'] // 2, f"the network does not fit in the weight memory: {words} words out of {hw['WEIGHT_DEPTH'] // 2}"
    warn = []
    # the state memory stores the neurons in groups: the total must be a multiple of 8
    # on the dual core and of 16 on the quad core, otherwise the last neurons lose their state
    assert sum(neurons) % 8 == 0, f"the total number of neurons must be a multiple of 8: {sum(neurons)}"
    if sum(neurons) % 16:
        warn.append(f"total neurons {sum(neurons)} not a multiple of 16: the network works only on the dual core")
    return warn


# ----------------------------------------------------------------------------------
# Flash: weights in the compact format + samples
# ----------------------------------------------------------------------------------
def weights_to_flash(weights, hw=None):
    """Integer weights -> bytes of the 4 flash sections of the dual core.

    Memory word (64 bits) = 2 neurons x 4 inputs, split into 4 slices of 16 bits:
        section A, B = even neuron  (inputs 0-1, inputs 2-3)
        section C, D = odd neuron
    Word address = layer base + neuron pair * (inputs/4) + group of 4 inputs.
    The layers follow one another, with no padding.
    """
    hw = hw or hw_params()
    depth = hw['WEIGHT_DEPTH']
    sec = [[], [], [], []]
    for w in weights:
        w = np.asarray(w, dtype=np.int64)
        assert w.shape[0] % 2 == 0 and w.shape[1] % 4 == 0
        assert w.min() >= -128 and w.max() <= 127, "weights outside the 8 bits"
        for j in range(w.shape[0]):
            a, b = (sec[2], sec[3]) if j % 2 else (sec[0], sec[1])
            for i in range(0, w.shape[1], 4):
                a += [int(w[j, i]) & 0xFF, int(w[j, i + 1]) & 0xFF]
                b += [int(w[j, i + 2]) & 0xFF, int(w[j, i + 3]) & 0xFF]
    out = []
    for s in sec:
        assert len(s) <= depth, "the network does not fit in the weight memory"
        out += s + [0] * (depth - len(s))
    return out


def flash_to_weights(data, topology, hw=None):
    """Inverse of weights_to_flash: bytes of the dual core flash -> list of weight matrices."""
    hw = hw or hw_params()
    depth = hw['WEIGHT_DEPTH']
    sec = [data[s * depth:(s + 1) * depth] for s in range(4)]
    pos = [0, 0, 0, 0]
    weights = []
    s8 = lambda v: v - 256 if v > 127 else v
    for l in range(len(topology) - 1):
        n_in, n_out = topology[l], topology[l + 1]
        w = np.zeros((n_out, n_in), dtype=np.int64)
        for j in range(n_out):
            ia, ib = (2, 3) if j % 2 else (0, 1)
            for i in range(0, n_in, 4):
                w[j, i], w[j, i + 1] = s8(sec[ia][pos[ia]]), s8(sec[ia][pos[ia] + 1])
                w[j, i + 2], w[j, i + 3] = s8(sec[ib][pos[ib]]), s8(sec[ib][pos[ib] + 1])
                pos[ia] += 2
                pos[ib] += 2
        weights.append(w)
    return weights


def samples_to_flash(raw, encoding):
    """Raw samples (samples, channels) -> bytes of the flash, channel 0 first.

    delta modulation : 1 byte per channel (8 bits)
    spike detection  : 2 bytes per channel (16 bits), most significant first
    """
    raw = np.asarray(raw, dtype=np.int64)
    if encoding == 'delta_modulation':
        assert raw.min() >= -128 and raw.max() <= 127, "samples outside the 8 bits"
        return [int(v) & 0xFF for v in raw.reshape(-1)]
    assert raw.min() >= -32768 and raw.max() <= 32767, "samples outside the 16 bits"
    out = []
    for v in raw.reshape(-1):
        out += [(int(v) >> 8) & 0xFF, int(v) & 0xFF]
    return out


def flash_to_samples(data, channels, encoding, hw=None):
    """Inverse of samples_to_flash, starting from the bytes of the whole flash."""
    hw = hw or hw_params()
    b = np.array(data[4 * hw['WEIGHT_DEPTH']:], dtype=np.int64)
    if encoding == 'delta_modulation':
        return wrap_signed(b, 8).reshape(-1, channels)
    b = b.reshape(-1, 2)
    return wrap_signed(b[:, 0] * 256 + b[:, 1], 16).reshape(-1, channels)


def read_flash(path):
    return [int(t, 16) for t in open(path).read().split()]


def write_flash(path, data):
    with open(path, 'w') as f:
        for i in range(0, len(data), 16):
            f.write(' '.join('%02x' % b for b in data[i:i + 16]) + ' \n')


def dual_to_quad(data, topology):
    """Same flash for the quad core: same weights, grouped 4 neurons per word."""
    sys.path.insert(0, os.path.join(REPO, 'tools'))
    from flash_dual_to_quad import dual_to_quad as d2q
    return d2q(data, topology)


# ----------------------------------------------------------------------------------
# firmware constants.h
# ----------------------------------------------------------------------------------
def constants_h(app, topology, decay, threshold, outputs=None, time=None, ratio=10, gain=4, ref_period=10,
                reset_sub=0):
    """Text of firmware/applications/<app>/constants.h.

    topology  : [inputs, neurons L1, ..., L4]
    decay     : integer decays d (the firmware writes 4096 - d)
    threshold : integer thresholds of the hidden layers (the last layer has the unreachable threshold)
    outputs   : sEMG, real outputs sent on the UART (default: all the neurons of the last layer)
    time      : timer period in cycles of the timer clock, minus 2: default sEMG 48 (10 kHz clock), iEEG 6 (100 kHz clock)
    ratio, gain, ref_period : iEEG, spike detection settings written by the firmware
                (samples per bin, threshold gain, refractory period in samples)
    """
    n_in, neurons = topology[0], topology[1:]
    L = len(neurons)
    s = '#define WEIGHT_DEPTH 8192\n'
    if app == 'sEMG':
        s += f'#define CHANNELS {n_in // 2}\n'
        s += f'#define TIME {48 if time is None else time}\n'
        s += f'#define INPUT_CHANNELS {n_in}\n'
        for i, n in enumerate(neurons[:-1]):
            s += f'#define NEURON_{i + 1} {n}\n'
        out = neurons[-1] if outputs is None else outputs
        if out != neurons[-1]:
            s += (f'#define NEURON_{L} {neurons[-1]}      // {out} real outputs, padded to {neurons[-1]} '
                  '(multiple of 4) with zero weights\n')
        else:
            s += f'#define NEURON_{L} {neurons[-1]}\n'
        s += ('// true outputs of the network: only these go on the UART (the padding neurons '
              'are always 0)\n')
        s += f'#define OUTPUTS {out}\n'
        s += f'#define LAYERS {L}\n'
    else:
        s += f'#define CHANNELS {n_in}\n'
        s += ("// 16-bit samples in spike detection: 2 bytes per channel in the flash, the most "
              "significant one first\n")
        s += '#define SAMPLE_BYTES (2*CHANNELS)\n'
        s += ('// spike detection settings (SD_BIN_SIZE_ADDR, SD_THR_GAIN_ADDR, SD_REF_PERIOD_ADDR registers):\n'
              '// samples per bin = per inference, threshold gain, refractory period in samples\n')
        s += f'#define SAMPLES_PER_STEP {ratio}\n'
        s += f'#define SD_THR_GAIN {gain}\n'
        s += f'#define SD_REF_PERIOD {ref_period}\n'
        s += '#define ENCODING_TYPE 1\n'
        t = 6 if time is None else time
        s += '// one timer interrupt per sample; the network runs one inference every SAMPLES_PER_STEP periods.\n'
        s += (f'// period = (TIME+2) clock cycles of the timer clock: with TIME {t} and a 100 kHz timer clock, '
              f'{t + 2} clock cycles = {(t + 2) * 10} us ({100 / (t + 2):.1f} kHz sampling)\n')
        s += f'#define TIME {t}\n'
        s += f'#define LAYERS {L}\n'
        s += f'#define INPUT_CHANNELS {n_in}\n'
        for i, n in enumerate(neurons):
            s += f'#define NEURON_{i + 1} {n}\n'
    s += '\n// decay (multiplier, 4096 = no decay) and threshold of each layer\n'
    for i in range(L):
        s += f'#define VOLTAGE_DECAY_{i + 1} (4096-{int(decay[i])})\n'
    for i in range(L - 1):
        s += f'#define THRESHOLD_{i + 1} {int(threshold[i])}\n'
    s += ("// output layer: unreachable threshold (the hardware saturates it to the precision of the "
          "potential)\n")
    s += f'#define THRESHOLD_{L} 0x7FFFFFFF\n'
    s += '// reset after a spike (NEURON_RESET_ADDR register): 0 = to zero, 1 = subtraction of the threshold\n'
    s += f'#define NEURON_RESET {int(reset_sub)}\n'
    s += '\n#define WEIGHT_1_ADDR 1048576\n#define WEIGHT_2_ADDR WEIGHT_1_ADDR+WEIGHT_DEPTH\n'
    s += '#define WEIGHT_3_ADDR WEIGHT_2_ADDR+WEIGHT_DEPTH\n#define WEIGHT_4_ADDR WEIGHT_3_ADDR+WEIGHT_DEPTH\n'
    s += '#define SAMPLE_ADDR   WEIGHT_4_ADDR+WEIGHT_DEPTH\n'
    if app == 'sEMG':
        s += '\n// 0 = delta modulation, 1 = spike detection (see peripherals.h)\n#define ENCODING_TYPE 0\n'
    return s


# ----------------------------------------------------------------------------------
# Complete export
# ----------------------------------------------------------------------------------
def export(app, weights, decay, threshold, raw, enc_init, out_dir, outputs=None, hw=None):
    """Generates all the files for the simulation and returns a summary.

    app       : 'sEMG' (delta modulation) or 'IEEG' (spike detection)
    weights   : list of matrices of 8-bit integer weights (neurons, inputs), one per layer
    decay     : integer decays per layer (4096 - multiplier)
    threshold : integer thresholds of the hidden layers (one fewer than the layers)
    raw       : raw samples (samples, channels), 8 bits for sEMG and 16 bits for iEEG
    enc_init  : (channels,) delta for sEMG, initial thresholds for iEEG
    out_dir   : folder in which to write the files
    outputs   : real outputs of the network (default: all the neurons of the last layer)
    """
    hw = hw or hw_params()
    cfg = APPS[app]
    layers = len(weights)
    assert layers == hw['MAX_LAYERS'], "the current firmware loads 4 layers"
    topology = [weights[0].shape[1]] + [w.shape[0] for w in weights]
    warnings = check_topology(topology, hw)
    width = hw['POTENTIAL_WIDTH']
    thr_all = list(threshold) + [(1 << (width - 1)) - 1]

    raw = np.asarray(raw, dtype=np.int64)
    if cfg['encoding'] == 'delta_modulation':
        assert 2 * raw.shape[1] == topology[0], "network inputs = 2 * channels"
        spikes_in = delta_modulation(raw, enc_init, dw=hw['DM_DW'])
    else:
        assert raw.shape[1] == topology[0], "network inputs = channels"
        spikes_in, _ = spike_detection(raw, enc_init, dw=hw['SD_DW'], window=hw['SD_WINDOW'],
                                       ref_period=hw['SD_REF_PERIOD'], ratio=hw['SD_RATIO'],
                                       gain=hw['SD_THR_GAIN'], ref_max=hw['SD_REF_MAX'])
    volt, spk, overflow = snn_int(spikes_in, weights, decay, thr_all, width, reset_sub=hw['NEURON_RESET'])
    v_out = volt[-1]
    if overflow:
        warnings.append(f"a potential goes outside the {width} bits: the hardware may differ")

    os.makedirs(out_dir, exist_ok=True)
    flash = weights_to_flash(weights, hw) + samples_to_flash(raw, cfg['encoding'])
    write_flash(os.path.join(out_dir, 'flash_dual_core.txt'), flash)
    if sum(topology[1:]) % 16 == 0:
        write_flash(os.path.join(out_dir, 'flash_quad_core.txt'), dual_to_quad(flash, topology))
    init_bits = hw['DM_DW'] if cfg['encoding'] == 'delta_modulation' else hw['SD_DW']
    assert min(enc_init) >= 0 and max(enc_init) < (1 << (init_bits - 1)), \
        f"initial values of the encoding outside the {init_bits} bits"
    with open(os.path.join(out_dir, cfg['init_file']), 'w') as f:
        f.write('\n'.join('%02x' % int(v) for v in enc_init) + '\n')
    with open(os.path.join(out_dir, 'constants.h'), 'w') as f:
        f.write(constants_h(app, topology, decay, threshold, outputs=outputs, ratio=hw['SD_RATIO'],
                                gain=hw['SD_THR_GAIN'], ref_period=hw['SD_REF_PERIOD'],
                                reset_sub=hw['NEURON_RESET']))
    # as in the original generator: the first (layers - 1) outputs are the transient of the pipeline
    with open(os.path.join(out_dir, 'snn_inference.txt'), 'w') as f:
        f.write('\n'.join(str(int(v)) for v in v_out[layers - 1:, 0]))
    with open(os.path.join(out_dir, 'snn_inference_xy.txt'), 'w') as f:
        f.write('\n'.join('%d %d' % (v[0], v[1]) for v in v_out[layers - 1:]))
    with open(os.path.join(out_dir, 'encoded_input.txt'), 'w') as f:
        for g in spikes_to_groups(spikes_in):
            f.write(' '.join(format(int(v), '04b') for v in g) + ' \n')

    return dict(app=app, topology=topology, steps=int(spikes_in.shape[0]), samples=int(raw.shape[0]),
                input_spikes=int(spikes_in.sum()), layer_spikes=[int(s.sum()) for s in spk[:-1]],
                v_out=v_out, spikes_in=spikes_in, warnings=warnings, out_dir=out_dir)


def install(app, out_dir, repo=REPO):
    """Copies the generated files to where the simulation and the firmware read them."""
    import shutil
    cfg = APPS[app]
    mem = os.path.join(repo, 'sim', 'mem', cfg['sim'])
    tgt = os.path.join(repo, 'sim', 'target', cfg['sim'])
    done = []
    for name, dst in (('flash_dual_core.txt', mem), ('flash_quad_core.txt', mem), (cfg['init_file'], mem),
                      ('snn_inference.txt', tgt), ('snn_inference_xy.txt', tgt), ('encoded_input.txt', tgt),
                      ('constants.h', os.path.join(repo, 'firmware', 'applications', app))):
        src = os.path.join(out_dir, name)
        if os.path.exists(src):
            os.makedirs(dst, exist_ok=True)
            shutil.copy(src, os.path.join(dst, name))
            done.append(os.path.relpath(os.path.join(dst, name), repo))
    return done
