#!/usr/bin/env python3
"""Converts a dual core flash file (compact format) into the quad core one.

The weights are the same, only the way they are grouped into the memory words changes.

  dual : 64 bit word = 2 neurons x 4 inputs. 4 sections of 4096 16 bit words:
         A, B = even neuron (inputs 0-1, 2-3);  C, D = odd neuron.
  quad : 128 bit word = 4 neurons x 4 inputs. 4 sections, each with two halves of
         2048 16 bit words: the first half contains neurons 0 and 1 of the group of 4,
         the second one neurons 2 and 3. Inside a half the sections are as in the dual
         (1, 2 = first neuron; 3, 4 = second neuron).

In both:  word = layer base + neuron group * (inputs/4) + group of 4 inputs

Usage: flash_dual_to_quad.py <flash dual> <flash quad> <inputs> <neurons L1> <L2> <L3> <L4>
"""
import sys

def dual_to_quad(data, topo):
    """data: list of bytes of the dual file; returns the list of bytes of the quad file."""
    DW, QW = 4096, 2048                                    # words per section (dual) and per half (quad)
    nl = len(topo) - 1
    assert all(topo[l + 1] % 4 == 0 and topo[l] % 4 == 0 for l in range(nl)), "inputs and neurons multiples of 4"
    dsize = [(topo[l] // 4) * (topo[l + 1] // 2) for l in range(nl)]
    qsize = [(topo[l] // 4) * (topo[l + 1] // 4) for l in range(nl)]
    assert sum(dsize) <= DW and sum(qsize) <= QW, "the network does not fit in the weight memory"
    dbase = [sum(dsize[:l]) for l in range(nl)]
    qbase = [sum(qsize[:l]) for l in range(nl)]
    dsec = [data[s * DW * 2:(s + 1) * DW * 2] for s in range(4)]
    assert not any(any(sec[2 * sum(dsize):]) for sec in dsec), "weights beyond the end of the network: wrong topology?"
    qsec = [[0] * (2 * QW * 2) for _ in range(4)]
    for l in range(nl):
        g = topo[l] // 4                                   # groups of 4 inputs
        for q in range(topo[l + 1] // 4):                  # group of 4 neurons
            for half in range(2):                          # pair of neurons (2q + half in the dual)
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
    print("%s: written for topology %s" % (dst, topo))
