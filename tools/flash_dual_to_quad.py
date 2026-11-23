#!/usr/bin/env python3
"""Converte un file flash del dual core (formato compatto) in quello del quad core.

I pesi sono gli stessi, cambia solo come sono raggruppati nelle parole di memoria.

  dual : parola da 64 bit = 2 neuroni x 4 ingressi. 4 sezioni da 4096 parole a 16 bit:
         A, B = neurone pari (ingressi 0-1, 2-3);  C, D = neurone dispari.
  quad : parola da 128 bit = 4 neuroni x 4 ingressi. 4 sezioni, ognuna con due meta' da
         2048 parole a 16 bit: la prima meta' contiene i neuroni 0 e 1 del gruppo di 4,
         la seconda i neuroni 2 e 3. Dentro una meta' le sezioni sono come nel dual
         (1, 2 = primo neurone; 3, 4 = secondo neurone).

In entrambi:  parola = base del layer + gruppo di neuroni * (ingressi/4) + gruppo di 4 ingressi

Uso: flash_dual_to_quad.py <flash dual> <flash quad> <ingressi> <neuroni L1> <L2> <L3> <L4>
"""
import sys

def dual_to_quad(data, topo):
    """data: lista di byte del file dual; restituisce la lista di byte del file quad."""
    DW, QW = 4096, 2048                                    # parole per sezione (dual) e per meta' (quad)
    nl = len(topo) - 1
    assert all(topo[l + 1] % 4 == 0 and topo[l] % 4 == 0 for l in range(nl)), "ingressi e neuroni multipli di 4"
    dsize = [(topo[l] // 4) * (topo[l + 1] // 2) for l in range(nl)]
    qsize = [(topo[l] // 4) * (topo[l + 1] // 4) for l in range(nl)]
    assert sum(dsize) <= DW and sum(qsize) <= QW, "la rete non sta nella memoria dei pesi"
    dbase = [sum(dsize[:l]) for l in range(nl)]
    qbase = [sum(qsize[:l]) for l in range(nl)]
    dsec = [data[s * DW * 2:(s + 1) * DW * 2] for s in range(4)]
    assert not any(any(sec[2 * sum(dsize):]) for sec in dsec), "pesi oltre la fine della rete: topologia sbagliata?"
    qsec = [[0] * (2 * QW * 2) for _ in range(4)]
    for l in range(nl):
        g = topo[l] // 4                                   # gruppi di 4 ingressi
        for q in range(topo[l + 1] // 4):                  # gruppo di 4 neuroni
            for half in range(2):                          # coppia di neuroni (2q + half nel dual)
                for i in range(g):
                    dw = dbase[l] + (2 * q + half) * g + i
                    qw = half * QW + qbase[l] + q * g + i
                    for s in range(4):
                        qsec[s][2 * qw:2 * qw + 2] = dsec[s][2 * dw:2 * dw + 2]
    return [b for sec in qsec for b in sec] + data[4 * DW * 2:]

def write_flash(path, out):
    with open(path, 'w') as f:
        for i in range(0, len(out), 16):
            f.write(' '.join('%02x' % b for b in out[i:i + 16]) + ' \n')

if __name__ == '__main__':
    src, dst = sys.argv[1], sys.argv[2]
    topo = [int(a) for a in sys.argv[3:]]
    write_flash(dst, dual_to_quad([int(t, 16) for t in open(src).read().split()], topo))
    print("%s: scritto per la topologia %s" % (dst, topo))
