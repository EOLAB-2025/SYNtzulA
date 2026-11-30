#!/usr/bin/env python3
"""SYNtzulA: esempio completo con dati sintetici.

Percorre tutto il flusso che porta da un dataset ai file usati dalla simulazione del chip,
usando dati generati qui dentro: non serve nessun dataset esterno.

  1. dati sintetici   campioni grezzi, come quelli che il chip legge dalla flash
  2. encoding         il modello Python dell'encoding del chip
  3. training         una rete spiking piccola, allenata per una sola epoca (mezzo minuto su CPU)
  4. esportazione     pesi interi, decay, soglie, campioni e uscite attese
  5. installazione    i file vengono copiati dove li leggono il testbench e il firmware

Uso:
    python3 synthetic_demo.py sEMG        delta modulation, campioni a 8 bit, un'inferenza per campione
    python3 synthetic_demo.py IEEG        spike detection, campioni a 16 bit, un'inferenza ogni 10 campioni
    python3 synthetic_demo.py sEMG --no-install      genera i file senza copiarli in sim/ e firmware/

Senza argomenti usa il valore di APP scritto qui sotto.
Servono numpy e torch; matplotlib e' facoltativo (salva i grafici in out/synthetic_<APP>/).
"""

#======================================================================================
# Impostazioni
#======================================================================================
# APP sceglie l'applicazione, e con essa l'encoding. Si puo' passare anche come primo
# argomento sulla riga di comando.

import sys
APP = 'IEEG'            # 'sEMG' = delta modulation, 'IEEG' = spike detection
if len(sys.argv) > 1 and not sys.argv[1].startswith('-'):
    APP = sys.argv[1]
assert APP in ('sEMG', 'IEEG'), "applicazione sconosciuta: usare sEMG oppure IEEG"





CHANNELS    = 16 if APP == 'sEMG' else 96   # canali dell'encoding (multiplo di 4)
HIDDEN      = [32, 32, 16]                  # neuroni dei tre layer nascosti (multipli di 4)
N_OUT       = 2                             # uscite vere della rete
N_OUT_HW    = 16                            # neuroni dell'ultimo layer nell'hardware (uscite vere + zeri)


TRAIN_STEPS  = 10000    # passi (inferenze) usati per il training
EXPORT_STEPS = 300      # passi esportati per la simulazione del chip
SEARCH_STEPS = 1500     # passi generati in piu' tra cui scegliere l'inizio dei dati esportati
FIRST_WINDOW = 8        # inferenze iniziali guardate per scegliere l'inizio
EPOCHS       = 1        # una sola epoca
SEED         = 1

INSTALL = '--no-install' not in sys.argv   # copia i file generati in sim/ e firmware/ (sovrascrive quelli dell'applicazione)

import os
import numpy as np
import torch
try:
    import matplotlib
    matplotlib.use('Agg')                    # grafici su file, senza finestre
    import matplotlib.pyplot as plt
except ImportError:
    plt = None                               # senza matplotlib i grafici vengono saltati

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, 'common'))
import syntzula_hw as hw_lib

hw = hw_lib.hw_params()
cfg = hw_lib.APPS[APP]
RATIO = hw['SD_RATIO'] if cfg['encoding'] == 'spike_detection' else 1   # campioni per inferenza
N_IN = 2 * CHANNELS if cfg['encoding'] == 'delta_modulation' else CHANNELS
OUT_DIR = os.path.join(HERE, 'out', 'synthetic_' + APP)
os.makedirs(OUT_DIR, exist_ok=True)

def save_plot(name):
    plt.tight_layout()
    plt.savefig(os.path.join(OUT_DIR, name), dpi=110)
    plt.close('all')

rng = np.random.default_rng(SEED)
torch.manual_seed(SEED)
print(f"{APP}: {cfg['encoding']}, {CHANNELS} canali -> {N_IN} ingressi della rete, potenziale a {hw['POTENTIAL_WIDTH']} bit")
if N_OUT_HW != hw['NEURON_4']:
    print(f"ATTENZIONE: il testbench conta le uscite con NEURON_4 di rtl/define.v ({hw['NEURON_4']}): N_OUT_HW dovrebbe avere lo stesso valore")

#======================================================================================
# 1. Dati sintetici
#======================================================================================
#
# Due segnali lenti y1(t) e y2(t) fanno da grandezza da stimare (come le due componenti della velocita' nell'iEEG). Ogni canale dipende da una loro combinazione:
#
# - sEMG: rumore la cui ampiezza segue la combinazione, come l'inviluppo di un segnale elettromiografico. Campioni a 8 bit.
# - IEEG: rumore di fondo piu' picchi brevi, tanto piu' frequenti quanto piu' la combinazione e' alta, come gli spike di un elettrodo. Campioni a 16 bit.

def smooth_signal(n, width):
    """Segnale casuale lento, normalizzato tra -1 e 1."""
    x = np.convolve(rng.standard_normal(n + width), np.ones(width) / width, mode='valid')[:n]
    return x / np.abs(x).max()

def make_data(steps):
    """Restituisce i campioni grezzi (steps * RATIO, CHANNELS) e i due segnali da stimare (steps, 2)."""
    y = np.stack([smooth_signal(steps, 60), smooth_signal(steps, 90)], axis=1)
    drive = np.maximum(y @ GAINS.T, 0)                       # (steps, canali), >= 0
    if cfg['encoding'] == 'delta_modulation':
        amp = 6 + 40 * drive                                 # ampiezza del rumore
        raw = np.round(amp * rng.standard_normal((steps, CHANNELS)))
        raw = np.clip(raw, -128, 127)
    else:
        raw = rng.integers(-NOISE, NOISE + 1, size=(steps * RATIO, CHANNELS))
        fire = rng.random((steps, CHANNELS)) < np.clip(0.02 + 0.5 * drive, 0, 0.7)
        s, c = np.nonzero(fire)
        raw[s * RATIO + rng.integers(0, RATIO, size=len(s)), c] += PEAK
        raw = np.clip(raw, -32768, 32767)
    return raw.astype(np.int64), y

GAINS = rng.uniform(-1, 1, size=(CHANNELS, 2))               # quanto ogni canale dipende da y1 e y2
NOISE, PEAK = 20, 600                                        # iEEG: rumore +-NOISE, ampiezza dei picchi

raw_train, y_train = make_data(TRAIN_STEPS)
raw_test,  y_test  = make_data(EXPORT_STEPS)
print('campioni di training', raw_train.shape, ' campioni esportati', raw_test.shape,
      ' valori tra', raw_train.min(), 'e', raw_train.max())

if plt:
    fig, ax = plt.subplots(2, 1, figsize=(10, 4), sharex=False)
    n = 200 * RATIO
    ax[0].plot(raw_test[:n, :4]); ax[0].set_title('campioni grezzi, primi 4 canali'); ax[0].set_xlabel('campione')
    ax[1].plot(y_test[:200]); ax[1].set_title('segnali da stimare'); ax[1].set_xlabel('passo')
    save_plot('1_dati.png')

#======================================================================================
# 2. Encoding
#======================================================================================
#
# Qui gira lo stesso encoding del chip, con il modello bit-accurate di syntzula_hw.py. La rete viene quindi allenata esattamente sugli spike che vedra' nell'hardware.
#
# L'encoding ha un parametro per canale, che nel chip sta nella sua memoria:
#
# - delta modulation: il passo delta. Qui e' scelto in proporzione all'ampiezza media del canale.
# - spike detection: la soglia iniziale. L'hardware la aggiorna da solo ogni 8192 campioni come ampiezza media del segnale filtrato; qui si parte gia' da quel valore, calcolato sui dati di training.

if cfg['encoding'] == 'delta_modulation':
    enc_init = np.clip(np.round(0.8 * np.abs(raw_train).mean(axis=0)), 1, 127).astype(np.int64)
    encode = lambda raw: hw_lib.delta_modulation(raw, enc_init, dw=hw['DM_DW'])
else:
    # ampiezza media dell'uscita del filtro |x[n] - (x[n-1] + x[n-2]) / 2|, come la calcola l'hardware
    e = np.abs(raw_train[2:] - (raw_train[1:-1] + raw_train[:-2]) // 2)
    enc_init = np.clip(e.mean(axis=0).astype(np.int64), 1, 32767)
    encode = lambda raw: hw_lib.spike_detection(raw, enc_init, dw=hw['SD_DW'], window=hw['SD_WINDOW'],
                                                ref_period=hw['SD_REF_PERIOD'], ratio=RATIO)[0]

spk_train = encode(raw_train)
spk_test  = encode(raw_test)
print('parametro dell\'encoding per canale:', enc_init)
print('spike di training', spk_train.shape, ' frazione di ingressi attivi %.3f' % spk_train.mean())

if plt:
    plt.figure(figsize=(10, 3))
    t, c = np.nonzero(spk_test[:200])
    plt.scatter(t, c, s=4); plt.xlabel('passo'); plt.ylabel('ingresso della rete'); plt.title('spike dopo l\'encoding')
    save_plot('2_encoding.png')

#======================================================================================
# 3. Training
#======================================================================================
#
# La rete ha la stessa struttura di quella del chip: tre layer di neuroni LIF e un layer di uscita che integra senza generare spike.
#
# Per ogni neurone, a ogni passo:
#
# V = beta * V + somma dei pesi degli ingressi attivi; se V >= soglia il neurone genera uno spike e V torna a zero.
#
# Tra un layer e il successivo c'e' un passo di ritardo, come nell'hardware. Non ci sono bias.
#
# Il training usa gia' l'aritmetica del chip. Nel calcolo in avanti i pesi sono arrotondati a 8 bit e il decadimento e' troncato come nell'hardware; il gradiente passa attraverso questi arrotondamenti come se non ci fossero (*straight-through*) e attraverso lo spike con una funzione surrogata. In questo modo la rete allenata e quella che gira nel chip sono la stessa cosa, e non c'e' perdita dovuta alla quantizzazione dopo il training.
#
# SCALE e' il numero di livelli interi per unita' di potenziale: un peso vale intero / SCALE e la soglia THR diventa l'intero THR * SCALE.

BETA  = [0.90, 0.90, 0.90, 0.95]    # decadimento del potenziale per layer
THR   = 1.0                         # soglia dei layer nascosti
SCALE = 64                          # livelli interi per unita' (potenza di 2): pesi tra -127/64 e 127/64

# l'hardware calcola V = (V * (4096 - d)) >> 12 + stimolo
DECAY = [int(round((1 - b) * 4096)) for b in BETA]

torch.set_default_dtype(torch.float64)     # con 64 bit i conti su interi sono esatti

class SpikeFn(torch.autograd.Function):
    """Spike a gradino, con derivata surrogata (fast sigmoid)."""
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
        for f in self.fc:
            torch.nn.init.normal_(f.weight, std=1.0 / np.sqrt(f.in_features))

    def weights_int(self, k):
        """Pesi del layer k come interi a 8 bit."""
        return torch.round(self.fc[k].weight * SCALE).clamp(-127, 127)

    def forward(self, x):
        """x: (batch, passi, ingressi). Restituisce il potenziale del layer di uscita (batch, passi, uscite)."""
        B, T, _ = x.shape
        L = len(self.fc)
        # pesi quantizzati nel calcolo in avanti, gradiente verso i pesi continui
        W = [f.weight + (self.weights_int(k) / SCALE - f.weight).detach() for k, f in enumerate(self.fc)]
        v = [torch.zeros(B, f.out_features) for f in self.fc]
        prev = [torch.zeros(B, f.out_features) for f in self.fc]      # spike del passo precedente
        out = []
        for t in range(T):
            inp = x[:, t]
            new = []
            for k in range(L):
                soft = BETA[k] * v[k]
                hard = torch.trunc(v[k] * SCALE * (4096 - DECAY[k]) / 4096) / SCALE   # decadimento troncato, come il chip
                v[k] = soft + (hard - soft).detach() + inp @ W[k].T
                if k < L - 1:
                    s = SpikeFn.apply(v[k] - THR)
                    v[k] = v[k] * (1 - s)                              # reset a zero
                    new.append(s)
                    inp = prev[k]                                      # il layer dopo vede lo spike al passo successivo
            prev[:L - 1] = new
            out.append(v[-1])
        return torch.stack(out, dim=1)

net = SNN([N_IN] + HIDDEN + [N_OUT])

WINDOW, BATCH = 100, 32                  # finestre di 100 passi, una per ogni passo di partenza
starts = np.arange(0, TRAIN_STEPS - WINDOW)
X = torch.tensor(spk_train, dtype=torch.float64)
Y = torch.tensor(y_train, dtype=torch.float64)
opt = torch.optim.Adam(net.parameters(), lr=5e-3)

for epoch in range(EPOCHS):
    order = rng.permutation(starts)
    losses = []
    for i in range(0, len(order), BATCH):
        idx = order[i:i + BATCH]
        xb = torch.stack([X[s:s + WINDOW] for s in idx])
        yb = torch.stack([Y[s:s + WINDOW] for s in idx])
        loss = torch.nn.functional.mse_loss(net(xb)[:, 30:], yb[:, 30:])   # i primi passi sono il transitorio
        opt.zero_grad(); loss.backward(); opt.step()
        losses.append(loss.item())
    print(f'epoca {epoch + 1}: {len(losses)} aggiornamenti, errore iniziale {np.mean(losses[:10]):.4f}, '
          f'finale {np.mean(losses[-10:]):.4f}  (varianza del segnale da stimare {y_train.var():.4f})')

#======================================================================================
# 4. Esportazione verso l'hardware
#======================================================================================
#
# Quello che il chip riceve:
#
# - pesi interi a 8 bit con segno, gli stessi usati nel training;
# - soglie intere: THR * SCALE;
# - decay: l'hardware calcola V = (V * (4096 - d)) >> 12 + stimolo, quindi d = (1 - beta) * 4096;
# - ultimo layer portato a N_OUT_HW neuroni aggiungendo neuroni con pesi a zero, perche' l'hardware vuole i neuroni a multipli di 4.
#
# hw_lib.export rifa' encoding e rete con i modelli a interi del chip e scrive tutti i file. Le uscite attese sono quindi quelle che il chip deve produrre bit per bit.

w_int = [net.weights_int(k).detach().numpy().astype(np.int64) for k in range(len(net.fc))]
w_int[-1] = np.vstack([w_int[-1], np.zeros((N_OUT_HW - N_OUT, w_int[-1].shape[1]), dtype=np.int64)])
threshold = [int(THR * SCALE)] * len(HIDDEN)

# --- Inizio dei dati esportati ---
#
# Il chip parte con i potenziali a zero e gli spike devono attraversare i layer nascosti prima di muovere l'uscita: le prime inferenze
# valgono zero e in simulazione non dicono niente. Tra SEARCH_STEPS passi nuovi si sceglie l'inizio in cui l'uscita 1 (quella controllata
# dal testbench) diventa diversa da zero prima possibile, e a parita' quello con piu' inferenze non nulle tra le prime FIRST_WINDOW.
# Le uscite sono calcolate con il modello del chip a partire dallo stato di reset.

raw_pool, y_pool = make_data(SEARCH_STEPS + EXPORT_STEPS)
LAT = len(w_int) - 1                                  # passi di ritardo del modello tra ingresso e uscita
thr_all = list(threshold) + [(1 << (hw['POTENTIAL_WIDTH'] - 1)) - 1]
best, best_score = 0, None
for o in range(SEARCH_STEPS):
    spk_o = encode(raw_pool[o * RATIO:(o + FIRST_WINDOW + LAT) * RATIO])
    nz = hw_lib.snn_int(spk_o, w_int, DECAY, thr_all, hw['POTENTIAL_WIDTH'])[0][-1][LAT:, 0] != 0
    score = (int(np.argmax(nz)) if nz.any() else FIRST_WINDOW, -int(nz.sum()))
    if best_score is None or score < best_score:
        best, best_score = o, score
raw_test = raw_pool[best * RATIO:(best + EXPORT_STEPS) * RATIO]
y_test   = y_pool[best:best + EXPORT_STEPS]
spk_test = encode(raw_test)
print(f'inizio dei dati esportati: passo {best} di {SEARCH_STEPS}; inferenze a zero prima della prima non nulla: {best_score[0]}, '
      f'non nulle tra le prime {FIRST_WINDOW}: {-best_score[1]}')

res = hw_lib.export(APP, w_int, DECAY, threshold, raw_test, enc_init, OUT_DIR, outputs=N_OUT)

print('topologia hardware:', ' -> '.join(str(v) for v in res['topology']))
for k in range(len(w_int)):
    print(f'layer {k + 1}: pesi interi tra {w_int[k].min()} e {w_int[k].max()}, decay {DECAY[k]}'
          + (f', soglia {threshold[k]}' if k < len(threshold) else ', nessuno spike'))
print(f"inferenze esportate: {res['steps']} ({res['samples']} campioni); spike in ingresso {res['input_spikes']}, "
      f"spike dei layer nascosti {res['layer_spikes']}")
for w in res['warnings']:
    print('ATTENZIONE:', w)

# --- Controllo: rete allenata e modello del chip ---
#
# Il potenziale di uscita del modello a interi, diviso per SCALE, deve coincidere con quello della rete allenata: la differenza massima deve essere zero. Il grafico mostra anche quanto l'uscita segue il segnale da stimare dopo una sola epoca.

with torch.no_grad():
    v_float = net(torch.tensor(spk_test, dtype=torch.float64)[None])[0].numpy()
v_hw = res['v_out'][:, :N_OUT] / SCALE              # potenziale del chip riportato alla scala della rete

print('differenza massima tra rete allenata e modello del chip:', np.abs(v_float - v_hw).max())
for k in range(N_OUT):
    print(f'uscita {k + 1}: correlazione con il segnale da stimare {np.corrcoef(y_test[50:, k], v_hw[50:, k])[0, 1]:.3f}')

if plt:
    fig, ax = plt.subplots(N_OUT, 1, figsize=(10, 2.2 * N_OUT), sharex=True)
    for k in range(N_OUT):
        ax[k].plot(y_test[:, k], label='segnale da stimare')
        ax[k].plot(v_hw[:, k], label='uscita della rete (modello del chip)')
        ax[k].set_ylabel(f'uscita {k + 1}')
    ax[0].legend(ncol=2, fontsize=8); ax[-1].set_xlabel('passo')
    save_plot('3_uscite.png')

#======================================================================================
# 5. File per la simulazione
#======================================================================================
# I file generati sono in out/synthetic_<APP>/ e vanno copiati qui:
#
#   flash_dual_core.txt, flash_quad_core.txt                   pesi e campioni          sim/mem/<app>/
#   delta.txt oppure thr.txt                                   parametro dell'encoding  sim/mem/<app>/
#   snn_inference.txt, snn_inference_xy.txt, encoded_input.txt uscite attese            sim/target/<app>/
#   constants.h                                                costanti del firmware    firmware/applications/<APP>/
#
# Senza --no-install vengono copiati al loro posto, sostituendo quelli dell'applicazione scelta.
# Per tornare ai file originali: git checkout sim firmware

print('\nfile generati in', OUT_DIR + ':\n  ', ', '.join(sorted(os.listdir(OUT_DIR))))
if INSTALL:
    for f in hw_lib.install(APP, OUT_DIR):
        print('copiato:', f)
    core = ' IEEG' if APP == 'IEEG' else ''
    print(f'\nPer simulare, dalla cartella principale del repo:  make simulate_dual_core{core}   oppure   make simulate_quad_core{core}')
    print('Le inferenze stampate dal testbench devono coincidere con sim/target/' + cfg['sim'] + '/snn_inference.txt')
else:
    print('\nfile non installati (--no-install): sim/ e firmware/ non sono stati toccati')
