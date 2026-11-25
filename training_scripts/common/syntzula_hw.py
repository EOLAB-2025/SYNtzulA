"""Modelli bit-accurate dell'hardware SYNtzulA e scrittura dei file per la simulazione.

Serve solo numpy. Il percorso e' lo stesso del chip:

    campioni grezzi -> encoding (delta modulation o spike detection) -> rete a interi

e i file prodotti sono quelli letti dal testbench e dal firmware:

    flash_dual_core.txt, flash_quad_core.txt   pesi + campioni, per i due core
    delta.txt (sEMG) oppure thr.txt (iEEG)     contenuto iniziale della memoria dell'encoding
    constants.h                                costanti del firmware
    snn_inference.txt, encoded_input.txt       uscite attese

I modelli sono verificati contro i file di riferimento del repo da check_sim_files.py.
"""
import os
import re
import sys
import numpy as np

REPO = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))

# ----------------------------------------------------------------------------------
# Applicazioni: nome nel firmware, cartella in sim/, tipo di encoding
# ----------------------------------------------------------------------------------
APPS = {
    'sEMG': dict(sim='emg',  encoding='delta_modulation', encoding_type=0, init_file='delta.txt'),
    'IEEG': dict(sim='ieeg', encoding='spike_detection',  encoding_type=1, init_file='thr.txt'),
}

# ----------------------------------------------------------------------------------
# Parametri dell'hardware
# ----------------------------------------------------------------------------------
def hw_params(repo=REPO):
    """Parametri di rtl/define.v piu' quelli fissi nell'RTL."""
    p = {}
    for m in re.finditer(r'^`define\s+(\w+)\s+(\d+)\s*$', open(os.path.join(repo, 'rtl', 'define.v')).read(), re.M):
        p[m.group(1)] = int(m.group(2))
    p.update(dict(
        MAX_INPUTS=p['INPUT_SPIKE_1'],    # ingressi della SNN e canali della spike detection
        MAX_NEURONS=128,                  # neuroni per layer (MAX_NEURONS in service_ihp.v)
        MAX_LAYERS=4,
        WEIGHT_DEPTH=8192,                # byte per sezione della flash = 4096 parole da 16 bit
        SD_DW=16, DM_DW=8,                # bit per campione (encoding_slot.sv)
        SD_WINDOW=8192,                   # finestra della soglia (Syntzulu.sv)
        SD_REF_PERIOD=10,                 # periodo refrattario in campioni (Syntzulu.sv)
        SD_RATIO=10,                      # campioni per inferenza (FREQUENCY_RATIO in spike_binning.sv)
    ))
    return p


def clogb2(depth):
    """Come la funzione omonima dell'RTL: numero di bit per rappresentare depth."""
    n = 0
    while depth > 0:
        depth >>= 1
        n += 1
    return n


def wrap_signed(v, bits):
    """Tronca a 'bits' bit e interpreta in complemento a due."""
    m = 1 << bits
    v = np.asarray(v, dtype=np.int64) & (m - 1)
    return np.where(v >= (m >> 1), v - m, v)


# ----------------------------------------------------------------------------------
# Encoding: delta modulation (delta_modulator_multichannel_ihp.v + encoding_slot_emg.sv)
# ----------------------------------------------------------------------------------
def delta_modulation(x, delta, dw=8):
    """x: (campioni, canali) interi con segno a 'dw' bit.  delta: (canali,).

    Per ogni canale l'hardware tiene il valore ricostruito 'prev' (zero all'inizio):
        x < prev - delta  -> spike negativo, prev = prev - delta
        x > prev + delta  -> spike positivo, prev = prev + delta
    Restituisce (campioni, 2*canali) con gli ingressi della rete nell'ordine
    canale 0 positivo, canale 0 negativo, canale 1 positivo, canale 1 negativo, ...
    Un'inferenza per campione.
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
def spike_detection(x, thr_init, dw=16, window=8192, ref_period=10, ratio=10):
    """x: (campioni, canali) interi con segno a 'dw' bit.  thr_init: (canali,) soglie iniziali.

    Per ogni campione e canale:
        filtro    : e = |x[n] - (x[n-1] + x[n-2]) / 2|
        soglia    : media di e su 'window' campioni; durante la finestra vale quella precedente
        detection : spike se e > 4 * soglia e il canale non e' nel periodo refrattario
    Gli spike di 'ratio' campioni consecutivi vengono messi in OR: un'inferenza ogni
    'ratio' campioni.
    Restituisce (frames, spikes): (campioni // ratio, canali) e (campioni, canali).
    """
    x = np.asarray(x, dtype=np.int64)
    n_samples, ch = x.shape
    L = clogb2(window - 1)
    nex_mask = (1 << (dw + L)) - 1
    ref_mask = (1 << clogb2(ref_period - 1)) - 1
    dw_mask = (1 << dw) - 1

    d1 = np.zeros(ch, dtype=np.int64)          # x[n-2]
    d2 = np.zeros(ch, dtype=np.int64)          # x[n-1]
    thr = np.asarray(thr_init, dtype=np.int64).copy()
    nex = np.zeros(ch, dtype=np.int64)         # soglia in costruzione
    ref = np.zeros(ch, dtype=np.int64)         # contatore refrattario
    t = 0                                      # contatore della finestra
    last = np.zeros(ch, dtype=bool)
    last[ch - 1] = True

    spikes = np.zeros((n_samples, ch), dtype=np.uint8)
    for n in range(n_samples):
        xn = x[n]
        # filtro
        adder = d1 + d2
        mean = np.where(adder < 0, wrap_signed(-(np.abs(adder) >> 1), dw), adder >> 1)
        filtered = wrap_signed(xn - mean, dw)
        enh = np.where(filtered < 0, wrap_signed(-filtered, dw), filtered) & dw_mask
        d1, d2 = d2, xn
        # soglia: l'ultimo canale vede il contatore della finestra gia' incrementato
        ct = np.where(last, (t + 1) % window, t)
        upd = np.where(ct == 0, enh, (nex + enh) & nex_mask)
        msb = (upd >> (dw + L - 1)) & 1
        shifted = np.where(msb == 1, ((~upd + 1) & nex_mask) >> L, upd >> L) & dw_mask
        thr_new = np.where(ct == window - 1, shifted, thr)
        # detection: usa la soglia letta, non quella appena calcolata
        over = enh > 4 * thr
        spikes[n] = (ref == 0) & over
        ref_upd = np.where(ref == ref_period - 1, 0, (ref + 1) & ref_mask)
        ref = np.where(over | (ref != 0), ref_upd, 0)
        thr, nex = thr_new, upd
        t = (t + 1) % window

    n_frames = n_samples // ratio
    frames = spikes[:n_frames * ratio].reshape(n_frames, ratio, ch).max(axis=1)
    return frames, spikes


# ----------------------------------------------------------------------------------
# Rete a interi (integrator.sv, snn_lp.sv)
# ----------------------------------------------------------------------------------
def right_shift(x, bits):
    """Scorrimento a destra del modulo, come l'hardware (arrotonda verso zero)."""
    return np.where(x < 0, -((-x) >> bits), x >> bits)


def snn_int(spikes_in, weights, decay, threshold, width=32):
    """Rete a interi come nell'hardware.

    spikes_in : (passi, ingressi) 0/1
    weights   : lista di matrici intere (neuroni, ingressi), una per layer, pesi a 8 bit
    decay     : lista di interi d; l'hardware calcola V = (V * (4096 - d)) >> 12 + stimolo
    threshold : lista di soglie intere; spike se V >= soglia, poi V torna a zero.
                L'ultimo layer non deve generare spike: soglia = massimo positivo.
    width     : bit del potenziale (POTENTIAL_WIDTH)
    Tra un layer e il successivo c'e' un passo di ritardo.
    Restituisce (potenziali, spike, overflow): due liste di matrici (passi, neuroni) e
    True se un potenziale e' uscito dai 'width' bit (l'hardware lo troncherebbe).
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
            v_old = np.where(s[t] == 1, 0, v[t])
        volt.append(v)
        spk.append(s)
        nxt = np.zeros_like(s)
        nxt[1:] = s[:-1]
        cur = nxt
    return volt, spk, overflow


def spikes_to_groups(spikes):
    """(passi, ingressi) -> (passi, ingressi/4): gruppi da 4, primo ingresso nel bit 3."""
    f = np.asarray(spikes, dtype=np.int64)
    n, ch = f.shape
    g = f.reshape(n, ch // 4, 4)
    return (g[:, :, 0] << 3) | (g[:, :, 1] << 2) | (g[:, :, 2] << 1) | g[:, :, 3]


# ----------------------------------------------------------------------------------
# Controllo della topologia contro i limiti dell'hardware
# ----------------------------------------------------------------------------------
def check_topology(topology, hw=None):
    """topology: [ingressi, neuroni L1, ..., neuroni Ln]. Restituisce la lista degli avvisi."""
    hw = hw or hw_params()
    n_in, neurons = topology[0], topology[1:]
    assert len(neurons) <= hw['MAX_LAYERS'], f"al massimo {hw['MAX_LAYERS']} layer"
    assert n_in % 4 == 0 and n_in <= hw['MAX_INPUTS'], f"ingressi multipli di 4 e <= {hw['MAX_INPUTS']}: {n_in}"
    assert all(n % 4 == 0 and n <= hw['MAX_NEURONS'] for n in neurons), \
        f"neuroni per layer multipli di 4 e <= {hw['MAX_NEURONS']}: {neurons}"
    words = sum((topology[l] // 4) * (topology[l + 1] // 2) for l in range(len(neurons)))
    assert words <= hw['WEIGHT_DEPTH'] // 2, f"la rete non sta nella memoria dei pesi: {words} parole su {hw['WEIGHT_DEPTH'] // 2}"
    warn = []
    # la memoria di stato salva i neuroni a gruppi: il totale deve essere multiplo di 8
    # sul dual core e di 16 sul quad core, altrimenti gli ultimi neuroni perdono lo stato
    assert sum(neurons) % 8 == 0, f"il totale dei neuroni deve essere multiplo di 8: {sum(neurons)}"
    if sum(neurons) % 16:
        warn.append(f"totale neuroni {sum(neurons)} non multiplo di 16: la rete funziona solo sul dual core")
    return warn


# ----------------------------------------------------------------------------------
# Flash: pesi nel formato compatto + campioni
# ----------------------------------------------------------------------------------
def weights_to_flash(weights, hw=None):
    """Pesi interi -> byte delle 4 sezioni della flash del dual core.

    Parola di memoria (64 bit) = 2 neuroni x 4 ingressi, divisa in 4 fette da 16 bit:
        sezione A, B = neurone pari  (ingressi 0-1, ingressi 2-3)
        sezione C, D = neurone dispari
    Indirizzo della parola = base del layer + coppia di neuroni * (ingressi/4) + gruppo di 4 ingressi.
    I layer sono uno di seguito all'altro, senza riempimenti.
    """
    hw = hw or hw_params()
    depth = hw['WEIGHT_DEPTH']
    sec = [[], [], [], []]
    for w in weights:
        w = np.asarray(w, dtype=np.int64)
        assert w.shape[0] % 2 == 0 and w.shape[1] % 4 == 0
        assert w.min() >= -128 and w.max() <= 127, "pesi fuori dagli 8 bit"
        for j in range(w.shape[0]):
            a, b = (sec[2], sec[3]) if j % 2 else (sec[0], sec[1])
            for i in range(0, w.shape[1], 4):
                a += [int(w[j, i]) & 0xFF, int(w[j, i + 1]) & 0xFF]
                b += [int(w[j, i + 2]) & 0xFF, int(w[j, i + 3]) & 0xFF]
    out = []
    for s in sec:
        assert len(s) <= depth, "la rete non sta nella memoria dei pesi"
        out += s + [0] * (depth - len(s))
    return out


def flash_to_weights(data, topology, hw=None):
    """Inverso di weights_to_flash: byte della flash del dual core -> lista di matrici di pesi."""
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
    """Campioni grezzi (campioni, canali) -> byte della flash, canale 0 per primo.

    delta modulation : 1 byte per canale (8 bit)
    spike detection  : 2 byte per canale (16 bit), il piu' significativo per primo
    """
    raw = np.asarray(raw, dtype=np.int64)
    if encoding == 'delta_modulation':
        assert raw.min() >= -128 and raw.max() <= 127, "campioni fuori dagli 8 bit"
        return [int(v) & 0xFF for v in raw.reshape(-1)]
    assert raw.min() >= -32768 and raw.max() <= 32767, "campioni fuori dai 16 bit"
    out = []
    for v in raw.reshape(-1):
        out += [(int(v) >> 8) & 0xFF, int(v) & 0xFF]
    return out


def flash_to_samples(data, channels, encoding, hw=None):
    """Inverso di samples_to_flash, a partire dai byte dell'intera flash."""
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
    """Stessa flash per il quad core: stessi pesi, raggruppati a 4 neuroni per parola."""
    sys.path.insert(0, os.path.join(REPO, 'tools'))
    from flash_dual_to_quad import dual_to_quad as d2q
    return d2q(data, topology)


# ----------------------------------------------------------------------------------
# constants.h del firmware
# ----------------------------------------------------------------------------------
def constants_h(app, topology, decay, threshold, outputs=None, time=None, ratio=10):
    """Testo di firmware/applications/<app>/constants.h.

    topology  : [ingressi, neuroni L1, ..., L4]
    decay     : decay interi d (il firmware scrive 4096 - d)
    threshold : soglie intere dei layer nascosti (l'ultimo layer ha la soglia irraggiungibile)
    outputs   : sEMG, uscite vere mandate sulla UART (default: tutti i neuroni dell'ultimo layer)
    time      : periodo del timer in colpi del clock lento meno 2 (10 kHz): default sEMG 50, iEEG 8
    """
    n_in, neurons = topology[0], topology[1:]
    L = len(neurons)
    s = '#define WEIGHT_DEPTH 8192\n'
    if app == 'sEMG':
        s += f'#define CHANNELS {n_in // 2}\n'
        s += f'#define TIME {50 if time is None else time}\n'
        s += f'#define INPUT_CHANNELS {n_in}\n'
        for i, n in enumerate(neurons[:-1]):
            s += f'#define NEURON_{i + 1} {n}\n'
        out = neurons[-1] if outputs is None else outputs
        if out != neurons[-1]:
            s += (f'#define NEURON_{L} {neurons[-1]}      // {out} uscite reali, portate a {neurons[-1]} '
                  '(multiplo di 4) con pesi a zero\n')
        else:
            s += f'#define NEURON_{L} {neurons[-1]}\n'
        s += ('// uscite vere della rete: solo queste vanno sulla UART (i neuroni di riempimento '
              'valgono sempre 0)\n')
        s += f'#define OUTPUTS {out}\n'
        s += f'#define LAYERS {L}\n'
    else:
        s += f'#define CHANNELS {n_in}\n'
        s += ("// campioni a 16 bit in spike detection: 2 byte per canale nella flash, il piu' "
              "significativo per primo\n")
        s += '#define SAMPLE_BYTES (2*CHANNELS)\n'
        s += f'#define SAMPLES_PER_STEP {ratio}\n'
        s += '#define ENCODING_TYPE 1\n'
        t = 8 if time is None else time
        s += '// un interrupt del timer per campione: i campioni arrivano a 1 kHz, quindi la rete fa\n'
        s += f"// un'inferenza ogni SAMPLES_PER_STEP periodi ({ratio} ms).\n"
        s += f'// periodo = (TIME+2) colpi del clock lento (10 kHz): TIME {t} -> {t + 2} colpi -> 1 ms\n'
        s += f'#define TIME {t}\n'
        s += f'#define LAYERS {L}\n'
        s += f'#define INPUT_CHANNELS {n_in}\n'
        for i, n in enumerate(neurons):
            s += f'#define NEURON_{i + 1} {n}\n'
    s += '\n// decay (moltiplicatore, 4096 = nessun decadimento) e soglia di ogni layer\n'
    for i in range(L):
        s += f'#define VOLTAGE_DECAY_{i + 1} (4096-{int(decay[i])})\n'
    for i in range(L - 1):
        s += f'#define THRESHOLD_{i + 1} {int(threshold[i])}\n'
    s += ("// layer di uscita: soglia irraggiungibile (l'hardware la satura alla precisione del "
          "potenziale)\n")
    s += f'#define THRESHOLD_{L} 0x7FFFFFFF\n'
    s += '\n#define WEIGHT_1_ADDR 1048576\n#define WEIGHT_2_ADDR WEIGHT_1_ADDR+WEIGHT_DEPTH\n'
    s += '#define WEIGHT_3_ADDR WEIGHT_2_ADDR+WEIGHT_DEPTH\n#define WEIGHT_4_ADDR WEIGHT_3_ADDR+WEIGHT_DEPTH\n'
    s += '#define SAMPLE_ADDR   WEIGHT_4_ADDR+WEIGHT_DEPTH\n'
    if app == 'sEMG':
        s += '\n// 0 = delta modulation, 1 = spike detection (vedi peripherals.h)\n#define ENCODING_TYPE 0\n'
    return s


# ----------------------------------------------------------------------------------
# Esportazione completa
# ----------------------------------------------------------------------------------
def export(app, weights, decay, threshold, raw, enc_init, out_dir, outputs=None, hw=None):
    """Genera tutti i file per la simulazione e restituisce un riepilogo.

    app       : 'sEMG' (delta modulation) oppure 'IEEG' (spike detection)
    weights   : lista di matrici di pesi interi a 8 bit (neuroni, ingressi), una per layer
    decay     : decay interi per layer (4096 - moltiplicatore)
    threshold : soglie intere dei layer nascosti (una in meno dei layer)
    raw       : campioni grezzi (campioni, canali), 8 bit per sEMG e 16 bit per iEEG
    enc_init  : (canali,) delta per sEMG, soglie iniziali per iEEG
    out_dir   : cartella in cui scrivere i file
    outputs   : uscite vere della rete (default: tutti i neuroni dell'ultimo layer)
    """
    hw = hw or hw_params()
    cfg = APPS[app]
    layers = len(weights)
    assert layers == hw['MAX_LAYERS'], "il firmware attuale carica 4 layer"
    topology = [weights[0].shape[1]] + [w.shape[0] for w in weights]
    warnings = check_topology(topology, hw)
    width = hw['POTENTIAL_WIDTH']
    thr_all = list(threshold) + [(1 << (width - 1)) - 1]

    raw = np.asarray(raw, dtype=np.int64)
    if cfg['encoding'] == 'delta_modulation':
        assert 2 * raw.shape[1] == topology[0], "ingressi della rete = 2 * canali"
        spikes_in = delta_modulation(raw, enc_init, dw=hw['DM_DW'])
    else:
        assert raw.shape[1] == topology[0], "ingressi della rete = canali"
        spikes_in, _ = spike_detection(raw, enc_init, dw=hw['SD_DW'], window=hw['SD_WINDOW'],
                                       ref_period=hw['SD_REF_PERIOD'], ratio=hw['SD_RATIO'])
    volt, spk, overflow = snn_int(spikes_in, weights, decay, thr_all, width)
    v_out = volt[-1]
    if overflow:
        warnings.append(f"un potenziale esce dai {width} bit: l'hardware puo' differire")

    os.makedirs(out_dir, exist_ok=True)
    flash = weights_to_flash(weights, hw) + samples_to_flash(raw, cfg['encoding'])
    write_flash(os.path.join(out_dir, 'flash_dual_core.txt'), flash)
    if sum(topology[1:]) % 16 == 0:
        write_flash(os.path.join(out_dir, 'flash_quad_core.txt'), dual_to_quad(flash, topology))
    init_bits = hw['DM_DW'] if cfg['encoding'] == 'delta_modulation' else hw['SD_DW']
    assert min(enc_init) >= 0 and max(enc_init) < (1 << (init_bits - 1)), \
        f"valori iniziali dell'encoding fuori dai {init_bits} bit"
    with open(os.path.join(out_dir, cfg['init_file']), 'w') as f:
        f.write('\n'.join('%02x' % int(v) for v in enc_init) + '\n')
    with open(os.path.join(out_dir, 'constants.h'), 'w') as f:
        f.write(constants_h(app, topology, decay, threshold, outputs=outputs, ratio=hw['SD_RATIO']))
    # come nel generatore originale: le prime (layer - 1) uscite sono il transitorio della pipeline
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
    """Copia i file generati dove li leggono la simulazione e il firmware."""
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
