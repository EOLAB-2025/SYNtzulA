#!/usr/bin/env python3
"""Ridispone i pesi di un file flash dal formato a campi fissi a quello compatto.

Il file flash contiene 4 sezioni di pesi da 8192 byte (le 4 fette da 16 bit della parola
di memoria, ognuna da 4096 parole), seguite dai campioni. I valori dei pesi non cambiano:
cambia solo la posizione di ogni layer all'interno delle sezioni.

  formato a campi fissi : il layer l inizia alla parola l * 1024
  formato compatto      : ogni layer inizia dove finisce il precedente

In entrambi, dentro un layer:  parola = coppia di neuroni * (ingressi/4) + gruppo di 4 ingressi

Quad core (opzione --quad): le 4 sezioni da 8192 byte contengono ognuna due meta' da 2048
parole (le due meta' da 64 bit della parola di memoria da 128 bit), quindi 8 blocchi da 2048
parole; una parola copre 4 neuroni invece di 2 e nel formato a campi fissi il layer l inizia
alla parola l * 512.

Uso: relayout_flash.py [--quad] <flash in> <flash out> <ingressi> <neuroni L1> <L2> <L3> <L4>
"""
import sys
QUAD = '--quad' in sys.argv
args = [a for a in sys.argv[1:] if a != '--quad']
# parole per blocco, numero di blocchi, parole per layer nel formato vecchio, neuroni per parola
SECTION_WORDS, NSEC, OLD_LAYER_WORDS, NPW = (2048, 8, 512, 4) if QUAD else (4096, 4, 1024, 2)

src, dst = args[0], args[1]
topo = [int(a) for a in args[2:7]]
sizes = [(topo[l] // 4) * (topo[l + 1] // NPW) for l in range(4)]        # parole per layer
bases = [sum(sizes[:l]) for l in range(4)]
assert sum(sizes) <= SECTION_WORDS, "la rete non sta nella memoria dei pesi: %d parole" % sum(sizes)
assert all(s <= OLD_LAYER_WORDS for s in sizes)

data = [int(t, 16) for t in open(src).read().split()]
out = list(data)
for sec in range(NSEC):
    o = sec * SECTION_WORDS * 2
    old = data[o: o + SECTION_WORDS * 2]
    new = [0] * (SECTION_WORDS * 2)
    for l in range(4):
        blk = old[2 * l * OLD_LAYER_WORDS: 2 * (l * OLD_LAYER_WORDS + sizes[l])]
        rest = old[2 * (l * OLD_LAYER_WORDS + sizes[l]): 2 * (l + 1) * OLD_LAYER_WORDS]
        assert not any(rest), "sezione %d, layer %d: dati oltre la dimensione attesa (file gia' compatto?)" % (sec, l + 1)
        new[2 * bases[l]: 2 * (bases[l] + sizes[l])] = blk
    out[o: o + SECTION_WORDS * 2] = new
with open(dst, 'w') as f:
    nw = NSEC * SECTION_WORDS * 2                       # byte dei pesi
    step = 2 if QUAD else 16                            # byte per riga, come nel file originale
    for i in range(0, nw, step):
        f.write(' '.join('%02x' % b for b in out[i:i + step]) + ' \n')
    for i in range(nw, len(out), 16):
        f.write(' '.join('%02x' % b for b in out[i:i + 16]) + ' \n')
print("%s: layer da %s parole, basi %s, totale %d su %d" % (dst, sizes, bases, sum(sizes), SECTION_WORDS))
