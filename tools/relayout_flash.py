#!/usr/bin/env python3
"""Rearranges the weights of a flash file from the fixed-field format to the compact one.

The flash file contains 4 weight sections of 8192 bytes (the 4 16 bit slices of the memory
word, each of 4096 words), followed by the samples. The weight values do not change:
only the position of each layer inside the sections changes.

  fixed-field format : layer l starts at word l * 1024
  compact format     : each layer starts where the previous one ends

In both, inside a layer:  word = pair of neurons * (inputs/4) + group of 4 inputs

Quad core (--quad option): the 4 sections of 8192 bytes each contain two halves of 2048
words (the two 64 bit halves of the 128 bit memory word), hence 8 blocks of 2048
words; a word covers 4 neurons instead of 2 and in the fixed-field format layer l starts
at word l * 512.

Usage: relayout_flash.py [--quad] <flash in> <flash out> <inputs> <neurons L1> <L2> <L3> <L4>
"""
import sys
QUAD = '--quad' in sys.argv
args = [a for a in sys.argv[1:] if a != '--quad']
# words per block, number of blocks, words per layer in the old format, neurons per word
SECTION_WORDS, NSEC, OLD_LAYER_WORDS, NPW = (2048, 8, 512, 4) if QUAD else (4096, 4, 1024, 2)

src, dst = args[0], args[1]
topo = [int(a) for a in args[2:7]]
sizes = [(topo[l] // 4) * (topo[l + 1] // NPW) for l in range(4)]        # words per layer
bases = [sum(sizes[:l]) for l in range(4)]
assert sum(sizes) <= SECTION_WORDS, "the network does not fit in the weight memory: %d words" % sum(sizes)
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
        assert not any(rest), "section %d, layer %d: data beyond the expected size (file already compact?)" % (sec, l + 1)
        new[2 * bases[l]: 2 * (bases[l] + sizes[l])] = blk
    out[o: o + SECTION_WORDS * 2] = new
with open(dst, 'w') as f:
    nw = NSEC * SECTION_WORDS * 2                       # weight bytes
    step = 2 if QUAD else 16                            # bytes per line, as in the original file
    for i in range(0, nw, step):
        f.write(' '.join('%02x' % b for b in out[i:i + step]) + ' \n')
    for i in range(nw, len(out), 16):
        f.write(' '.join('%02x' % b for b in out[i:i + 16]) + ' \n')
print("%s: layers of %s words, bases %s, total %d out of %d" % (dst, sizes, bases, sum(sizes), SECTION_WORDS))
