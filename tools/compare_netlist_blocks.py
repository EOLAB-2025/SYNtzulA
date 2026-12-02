#!/usr/bin/env python3
"""
compare_netlist_blocks.py - compares two FLAT netlists block by block.

It is used to see where the logic has grown between two versions of the chip. The ORFS netlists
are flat: the flip-flops and the memories keep the RTL path in their name
(service_ihp.mosquito.snn_lp_i.layer_lp_l1_i...), the logic gates do not (_12345_).
Here each gate is reassigned to a block:

  1. flip-flops, memories, cells with a path in the name -> the block written in the name
  2. gate whose output is a wire with a path           -> the block of that wire
  3. the others                                        -> the block of the logic they drive
                                                          (backwards from the registers), and if that
                                                          is not enough the one of the logic they
                                                          are driven by

Point 3 is an approximation: a gate shared between two blocks ends up in the one that
uses its output the most. The chip totals are exact, the breakdown is an estimate.

The cells added by the layout (antenna diodes, hold buffers, clock tree, filler)
are counted separately, so that a post-layout netlist can be compared with a post-synthesis one.

    python3 tools/compare_netlist_blocks.py --ref <old.v> --new <new.v> [--depth 4]
"""

import argparse
import glob
import os
import re
import sys
from collections import Counter, defaultdict

PLATFORM_LIB = os.environ.get("PLATFORM_LIB", "/home/luca/OpenROAD-flow-scripts_new/flow/platforms/ihp-sg13g2/lib")

OUT_PINS = {"X", "Y", "Q", "Q_N", "Z", "GCLK", "L_HI", "L_LO", "p2c", "A_DOUT", "pad"}
FLOP_RE  = re.compile(r"^sg13g2_(s?df|dl)")
PHYS_RE  = re.compile(r"^sg13g2_(fill|decap|tap)|^(FILLER|TAP|PHY)_")

# cells inserted by OpenROAD, recognized from the instance name
LAYOUT_CLASSES = [
    ("(layout) antenna diodes",       re.compile(r"^ANTENNA")),
    ("(layout) clock tree",           re.compile(r"^(clkbuf|clkload|delaybuf|clknet)")),
    ("(layout) hold buffers",         re.compile(r"^hold\d")),
    ("(layout) buffer timing/fanout", re.compile(r"^(fanout|rebuffer|place|wire|split|max_cap|max_length|load_slew|clone|input|output|buffer)\d")),
]

INST_RE = re.compile(r"^\s*(\\\S+|[A-Za-z_][\w$]*)\s+(?:#\s*\(.*?\)\s+)?(\\\S+|[A-Za-z_][\w$]*)\s*\(", re.S)
CONN_RE = re.compile(r"\.(\w+)\s*\(\s*([^()]*?)\s*\)")
NET_RE  = re.compile(r"\\\S+|[A-Za-z_][\w$]*")
KEYWORDS = {"wire", "input", "output", "inout", "assign", "reg", "module", "endmodule",
            "parameter", "supply0", "supply1", "defparam"}


def read_areas(lib_dir):
    areas = {}
    cell_re = re.compile(r'^\s*cell\s*\(\s*"?([\w$]+)"?\s*\)')
    area_re = re.compile(r'^\s*area\s*:\s*([0-9.eE+-]+)')
    for lib in sorted(glob.glob(os.path.join(lib_dir, "*typ*.lib"))):
        cur = None
        with open(lib, errors="replace") as f:
            for line in f:
                m = cell_re.match(line)
                if m:
                    cur = m.group(1)
                elif cur and cur not in areas:
                    m = area_re.match(line)
                    if m:
                        areas[cur] = float(m.group(1))
    return areas


def block_of(name, depth):
    """
    Name with a path -> block (tuple of components), or None if the name has no path.
    'service_ihp.mosquito.snn_lp_i.sum[3]' -> ('mosquito', 'snn_lp_i'): the service_ihp
    prefix, the last component (the signal) and the Yosys suffixes ($_DFF_...) are removed.
    """
    if name.startswith("\\"):
        name = name[1:]
    if not name.startswith("service_ihp."):
        return None
    name = name.split("$", 1)[0]
    name = re.sub(r"\[\d+\]", "", name)
    parts = [p for p in name.split(".") if p][1:-1]
    return tuple(parts[:depth]) if parts else ("(service_ihp level)",)


def parse(path):
    """-> list of (type, name, {pin: [wires]}) for all the instances of the top module."""
    cells, buf = [], []
    with open(path) as f:
        for line in f:
            s = line.strip()
            if not s or s.startswith("//") or s.startswith("(*"):
                continue
            buf.append(line)
            if ";" not in line:
                continue
            stmt = "".join(buf)
            buf = []
            first = stmt.split(None, 1)[0]
            if first in KEYWORDS:
                continue
            m = INST_RE.match(stmt)
            if not m:
                continue
            typ = m.group(1).lstrip("\\")
            name = m.group(2).lstrip("\\")
            conns = {}
            for pin, expr in CONN_RE.findall(stmt[m.end() - 1:]):
                conns[pin] = [n for n in NET_RE.findall(expr)]
            cells.append((typ, name, conns))
    return cells


def attribute(cells, depth):
    """-> list of labels (block tuple, or string for the special classes), one per cell."""
    label = [None] * len(cells)
    driver, sinks = {}, defaultdict(list)

    for i, (typ, name, conns) in enumerate(cells):
        if PHYS_RE.match(typ) or PHYS_RE.match(name):
            label[i] = "(physical) filler/tap"
            continue
        for cls, rx in LAYOUT_CLASSES:
            if rx.match(name):
                label[i] = cls
                break
        if label[i] is None and typ.startswith("sg13g2_IOPad"):
            label[i] = "(pad)"
        for pin, nets in conns.items():
            for n in nets:
                if pin in OUT_PINS or pin.startswith("A_DOUT"):
                    driver[n] = i
                else:
                    sinks[n].append(i)
        if label[i] is None:
            b = block_of(name, depth)
            if b:
                label[i] = b

    # 2. output on a wire with a path
    outs = [[] for _ in cells]
    for n, i in driver.items():
        outs[i].append(n)
    for i in range(len(cells)):
        if label[i] is None:
            for n in outs[i]:
                b = block_of(n, depth)
                if b:
                    label[i] = b
                    break

    def is_block(l):
        return isinstance(l, tuple)

    # 3a. backwards: a gate takes the most frequent block among those it drives
    changed = True
    while changed:
        changed = False
        for i in range(len(cells)):
            if label[i] is not None:
                continue
            c = Counter(label[j] for n in outs[i] for j in sinks.get(n, ()) if is_block(label[j]))
            if c:
                label[i] = c.most_common(1)[0][0]
                changed = True

    # 3b. forwards, for what is left (logic that drives only pads or layout cells)
    changed = True
    while changed:
        changed = False
        for i, (typ, name, conns) in enumerate(cells):
            if label[i] is not None:
                continue
            c = Counter()
            for pin, nets in conns.items():
                if pin in OUT_PINS:
                    continue
                for n in nets:
                    j = driver.get(n)
                    if j is not None and is_block(label[j]):
                        c[label[j]] += 1
            if c:
                label[i] = c.most_common(1)[0][0]
                changed = True

    return [l if l is not None else "(not attributed)" for l in label]


def measure(path, areas, depth):
    cells = parse(path)
    labels = attribute(cells, depth)
    tot = defaultdict(lambda: [0, 0, 0.0])      # path (tuple) -> cells, flops, area ; children included
    special = defaultdict(lambda: [0, 0, 0.0])
    unknown = set()
    for (typ, name, _), lab in zip(cells, labels):
        a = areas.get(typ)
        if a is None:
            unknown.add(typ)
            a = 0.0
        f = 1 if FLOP_RE.match(typ) else 0
        if isinstance(lab, tuple):
            for d in range(len(lab) + 1):
                t = tot[lab[:d]]
                t[0] += 1; t[1] += f; t[2] += a
        else:
            t = special[lab]
            t[0] += 1; t[1] += f; t[2] += a
    return tot, special, unknown, len(cells)


def main():
    ap = argparse.ArgumentParser(description="Block by block comparison of two flat netlists.")
    ap.add_argument("--ref", required=True, help="reference netlist (old version)")
    ap.add_argument("--new", required=True, help="new netlist")
    ap.add_argument("--depth", type=int, default=4, help="depth of the block tree (default 4)")
    ap.add_argument("--min-area", type=float, default=300.0,
                    help="hides the blocks below this area in both versions (default 300 um^2)")
    ap.add_argument("--lib-dir", default=PLATFORM_LIB)
    args = ap.parse_args()

    for p in (args.ref, args.new):
        if not os.path.exists(p):
            sys.exit(f"[compare_netlist_blocks] ERROR: {p} does not exist")

    areas = read_areas(args.lib_dir)
    R, Rs, unk_r, nr = measure(args.ref, areas, args.depth)
    N, Ns, unk_n, nn = measure(args.new, areas, args.depth)
    zero = [0, 0, 0.0]

    print(f"ref: {args.ref}   ({nr} instances)")
    print(f"new: {args.new}   ({nn} instances)")
    print("Each row includes the child blocks. Area in um^2.\n")
    hdr = (f"{'block':<52} {'cells ref':>9} {'cells new':>9} {'diff':>7}   "
           f"{'flop ref':>8} {'flop new':>8} {'diff':>6}   {'area ref':>10} {'area new':>10} {'diff':>9}")
    print(hdr)
    print("-" * len(hdr))

    def row(label, r, n, note=""):
        print(f"{label[:52]:<52} {r[0]:>9} {n[0]:>9} {n[0] - r[0]:>+7}   "
              f"{r[1]:>8} {n[1]:>8} {n[1] - r[1]:>+6}   {r[2]:>10.0f} {n[2]:>10.0f} {n[2] - r[2]:>+9.0f}{note}")

    for p in sorted(set(R) | set(N)):
        r, n = R.get(p, zero), N.get(p, zero)
        if p and max(r[2], n[2]) < args.min_area:
            continue
        label = ("  " * len(p)) + (p[-1] if p else "service_ihp (all the attributed logic)")
        note = "  <- new only" if p not in R else ("  <- ref only" if p not in N else "")
        row(label, r, n, note)

    print()
    for k in sorted(set(Rs) | set(Ns)):
        row(k, Rs.get(k, zero), Ns.get(k, zero))

    # ranking on the own logic of each block (children excluded)
    def exclusive(T):
        ex = {p: list(v) for p, v in T.items()}
        for p, v in T.items():
            if p:
                for i in range(3):
                    ex[p[:-1]][i] -= v[i]
        return ex

    er, en = exclusive(R), exclusive(N)
    rank = sorted(((en.get(p, zero)[2] - er.get(p, zero)[2], p) for p in set(er) | set(en)), reverse=True)
    print("\nBlocks with the largest area growth (own logic only, children excluded):\n")
    print(f"{'block':<70} {'cells':>7} {'flop':>6} {'area':>9}")
    for d, p in rank[:15]:
        if d <= 0:
            break
        r, n = er.get(p, zero), en.get(p, zero)
        print(f"{('.'.join(p) or '(top level)')[-70:]:<70} {n[0] - r[0]:>+7} {n[1] - r[1]:>+6} {d:>+9.0f}")

    unk = sorted((unk_r | unk_n))
    if unk:
        print(f"\nWARNING: cells without area in the .lib files (counted with area 0): {', '.join(unk[:8])}")


if __name__ == "__main__":
    main()
