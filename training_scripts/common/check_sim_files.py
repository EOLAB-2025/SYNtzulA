#!/usr/bin/env python3
"""Checks that the simulation files of the repo are consistent with the Python models.

For each application it reads flash, initial file of the encoding and constants.h, rebuilds
weights and samples, redoes encoding and network with the models of syntzula_hw.py and compares with the
expected outputs in sim/target. Then it rewrites flash and constants.h and checks that they match
those of the repo. It is the verification of the models and of the formats, without simulating the chip.

Usage: python3 check_sim_files.py [sEMG] [IEEG]
"""
import os
import re
import sys
import numpy as np
import syntzula_hw as hw_lib


def defines(path):
    """#define NAME value -> dictionary (integer values, also in the form (4096-42))."""
    d = {}
    for name, val in re.findall(r'^#define\s+(\w+)\s+(.+?)\s*(?://.*)?$', open(path).read(), re.M):
        m = re.fullmatch(r'\(?\s*(\d+)\s*-\s*(\d+)\s*\)?', val)
        if m:
            d[name] = int(m.group(1)) - int(m.group(2))
        elif re.fullmatch(r'\d+|0x[0-9a-fA-F]+', val):
            d[name] = int(val, 0)
    return d


def check(app):
    hw = hw_lib.hw_params()
    cfg = hw_lib.APPS[app]
    repo = hw_lib.REPO
    mem = os.path.join(repo, 'sim', 'mem', cfg['sim'])
    tgt = os.path.join(repo, 'sim', 'target', cfg['sim'])
    const_path = os.path.join(repo, 'firmware', 'applications', app, 'constants.h')
    c = defines(const_path)
    layers = c['LAYERS']
    topology = [c['INPUT_CHANNELS']] + [c[f'NEURON_{i + 1}'] for i in range(layers)]
    decay = [4096 - c[f'VOLTAGE_DECAY_{i + 1}'] for i in range(layers)]
    threshold = [c[f'THRESHOLD_{i + 1}'] for i in range(layers - 1)]
    width = hw['POTENTIAL_WIDTH']
    ok = True

    def report(name, good, detail=''):
        nonlocal ok
        ok &= bool(good)
        print('   %-52s %s %s' % (name, 'OK' if good else 'DIFFERENT', detail))

    print(f'{app}: topology {topology}, decay {decay}, thresholds {threshold}')
    flash = hw_lib.read_flash(os.path.join(mem, 'flash_dual_core.txt'))
    weights = hw_lib.flash_to_weights(flash, topology, hw)
    channels = c['CHANNELS']
    raw = hw_lib.flash_to_samples(flash, channels, cfg['encoding'], hw)
    init = np.array([int(v, 16) for v in open(os.path.join(mem, cfg['init_file'])).read().split()][:channels])

    # spike detection settings written by the firmware (reset values of the registers if absent)
    ratio = c.get('SAMPLES_PER_STEP', hw['SD_RATIO'])
    gain = c.get('SD_THR_GAIN', hw['SD_THR_GAIN'])
    ref_period = c.get('SD_REF_PERIOD', hw['SD_REF_PERIOD'])
    reset_sub = c.get('NEURON_RESET', hw['NEURON_RESET'])
    if cfg['encoding'] == 'delta_modulation':
        spikes_in = hw_lib.delta_modulation(raw, init, dw=hw['DM_DW'])
    else:
        spikes_in, _ = hw_lib.spike_detection(raw, init, dw=hw['SD_DW'], window=hw['SD_WINDOW'],
                                              ref_period=ref_period, ratio=ratio,
                                              gain=gain, ref_max=hw['SD_REF_MAX'])
    volt, spk, overflow = hw_lib.snn_int(spikes_in, weights, decay, threshold + [(1 << (width - 1)) - 1], width,
                                         reset_sub=reset_sub)
    v = volt[-1]
    print(f'   samples {raw.shape[0]}, inferences {spikes_in.shape[0]}, input spikes {int(spikes_in.sum())}, '
          f'spikes per layer {[int(s.sum()) for s in spk[:-1]]}')

    # encoding
    exp = [l.split() for l in open(os.path.join(tgt, 'encoded_input.txt')).read().strip().split('\n')]
    got = [[format(int(x), '04b') for x in g] for g in hw_lib.spikes_to_groups(spikes_in)]
    report('encoding  = sim/target/.../encoded_input.txt', exp == got, f'({len(got)} steps)')
    # network
    exp = [int(x) for x in open(os.path.join(tgt, 'snn_inference.txt')).read().split()]
    got = [int(x) for x in v[layers - 1:, 0]]
    report('network   = sim/target/.../snn_inference.txt', exp == got, f'({len(got)} inferences)')
    xy = os.path.join(tgt, 'snn_inference_xy.txt')
    if os.path.exists(xy):
        exp = [[int(a) for a in l.split()] for l in open(xy).read().strip().split('\n')]
        got = [[int(a), int(b)] for a, b in v[layers - 1:, :2]]
        report('network   = sim/target/.../snn_inference_xy.txt', exp == got)
    report(f'potentials within {width} bits', not overflow)
    # flash: rewrite
    again = hw_lib.weights_to_flash(weights, hw) + hw_lib.samples_to_flash(raw, cfg['encoding'])
    report('flash dual rewritten = flash_dual_core.txt', again == flash, f'({len(flash)} bytes)')
    quad_path = os.path.join(mem, 'flash_quad_core.txt')
    if os.path.exists(quad_path):
        report('flash quad rewritten = flash_quad_core.txt', hw_lib.dual_to_quad(again, topology) == hw_lib.read_flash(quad_path))
    # constants.h
    text = hw_lib.constants_h(app, topology, decay, threshold, outputs=c.get('OUTPUTS'), time=c.get('TIME'),
                              ratio=ratio, gain=gain, ref_period=ref_period, reset_sub=reset_sub)
    report('constants.h regenerated = the firmware one', text == open(const_path).read())
    return ok


if __name__ == '__main__':
    apps = sys.argv[1:] or list(hw_lib.APPS)
    res = [check(a) for a in apps]
    print('RESULT:', 'everything consistent' if all(res) else 'there are differences')
    sys.exit(0 if all(res) else 1)
