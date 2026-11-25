#!/usr/bin/env python3
"""Controlla che i file di simulazione del repo siano coerenti con i modelli Python.

Per ogni applicazione legge flash, file iniziale dell'encoding e constants.h, ricostruisce
pesi e campioni, rifa' encoding e rete con i modelli di syntzula_hw.py e confronta con le
uscite attese in sim/target. Poi riscrive flash e constants.h e controlla che coincidano
con quelli del repo. E' la verifica dei modelli e dei formati, senza simulare il chip.

Uso: python3 check_sim_files.py [sEMG] [IEEG]
"""
import os
import re
import sys
import numpy as np
import syntzula_hw as hw_lib


def defines(path):
    """#define NOME valore -> dizionario (valori interi, anche nella forma (4096-42))."""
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
        print('   %-52s %s %s' % (name, 'OK' if good else 'DIVERSO', detail))

    print(f'{app}: topologia {topology}, decay {decay}, soglie {threshold}')
    flash = hw_lib.read_flash(os.path.join(mem, 'flash_dual_core.txt'))
    weights = hw_lib.flash_to_weights(flash, topology, hw)
    channels = c['CHANNELS']
    raw = hw_lib.flash_to_samples(flash, channels, cfg['encoding'], hw)
    init = np.array([int(v, 16) for v in open(os.path.join(mem, cfg['init_file'])).read().split()][:channels])

    if cfg['encoding'] == 'delta_modulation':
        spikes_in = hw_lib.delta_modulation(raw, init, dw=hw['DM_DW'])
    else:
        spikes_in, _ = hw_lib.spike_detection(raw, init, dw=hw['SD_DW'], window=hw['SD_WINDOW'],
                                              ref_period=hw['SD_REF_PERIOD'], ratio=hw['SD_RATIO'])
    volt, spk, overflow = hw_lib.snn_int(spikes_in, weights, decay, threshold + [(1 << (width - 1)) - 1], width)
    v = volt[-1]
    print(f'   campioni {raw.shape[0]}, inferenze {spikes_in.shape[0]}, spike in ingresso {int(spikes_in.sum())}, '
          f'spike per layer {[int(s.sum()) for s in spk[:-1]]}')

    # encoding
    exp = [l.split() for l in open(os.path.join(tgt, 'encoded_input.txt')).read().strip().split('\n')]
    got = [[format(int(x), '04b') for x in g] for g in hw_lib.spikes_to_groups(spikes_in)]
    report('encoding  = sim/target/.../encoded_input.txt', exp == got, f'({len(got)} passi)')
    # rete
    exp = [int(x) for x in open(os.path.join(tgt, 'snn_inference.txt')).read().split()]
    got = [int(x) for x in v[layers - 1:, 0]]
    report('rete      = sim/target/.../snn_inference.txt', exp == got, f'({len(got)} inferenze)')
    xy = os.path.join(tgt, 'snn_inference_xy.txt')
    if os.path.exists(xy):
        exp = [[int(a) for a in l.split()] for l in open(xy).read().strip().split('\n')]
        got = [[int(a), int(b)] for a, b in v[layers - 1:, :2]]
        report('rete      = sim/target/.../snn_inference_xy.txt', exp == got)
    report(f'potenziali entro {width} bit', not overflow)
    # flash: riscrittura
    again = hw_lib.weights_to_flash(weights, hw) + hw_lib.samples_to_flash(raw, cfg['encoding'])
    report('flash dual riscritta = flash_dual_core.txt', again == flash, f'({len(flash)} byte)')
    quad_path = os.path.join(mem, 'flash_quad_core.txt')
    if os.path.exists(quad_path):
        report('flash quad riscritta = flash_quad_core.txt', hw_lib.dual_to_quad(again, topology) == hw_lib.read_flash(quad_path))
    # constants.h
    text = hw_lib.constants_h(app, topology, decay, threshold, outputs=c.get('OUTPUTS'), time=c.get('TIME'),
                              ratio=c.get('SAMPLES_PER_STEP', hw['SD_RATIO']))
    report('constants.h rigenerato = quello del firmware', text == open(const_path).read())
    return ok


if __name__ == '__main__':
    apps = sys.argv[1:] or list(hw_lib.APPS)
    res = [check(a) for a in apps]
    print('RISULTATO:', 'tutto coerente' if all(res) else 'ci sono differenze')
    sys.exit(0 if all(res) else 1)
