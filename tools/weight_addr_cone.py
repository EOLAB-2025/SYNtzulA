#!/usr/bin/env python3
"""
weight_addr_cone.py - isolates the logic that computes the address of the weight memory.

In a flat netlist the gates do not carry the module name, but one can go from the address
pins of the weight macros (A_ADDR) backwards, up to the registers: everything that is
crossed is the address logic. Each gate is then classified according to
the registers it depends on:

  multipliers     depends only on neuron_cnt / layer_counter / configuration registers
                  (layer bases and neuron_cnt * stride: the part removed by the accumulator)
  spike           depends only on the spike stack (spike_rd_addr: stays as it is)
  final sum       depends on both (sum base + spike_rd_addr and selection: partly stays)
  other           external access to the weights, BIST, etc.

With --genus it writes a script that, in a Genus session with netlist and VCD already loaded,
reports the power of each group.

    python3 tools/weight_addr_cone.py ORFS_netlists/final_layout/QuadCore.v --genus tmp/power_weight_addr.tcl
"""

import argparse
import os
import sys
from collections import defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import compare_netlist_blocks as cnb

CNT, CFG, STACK, OTHER = 1, 2, 4, 8


def source_class(name):
    """Class of the register (or macro) a path starts from."""
    if ".snn_lp_i.neuron_cnt" in name or ".snn_lp_i.layer_counter" in name or ".snn_lp_i.group_base" in name:
        return CNT
    if ".acc_top.aif." in name and any(k in name for k in (".neuron_", ".snn_input_channels", ".layers")):
        return CFG
    if ".snn_lp_i.stack_" in name:
        return STACK
    return OTHER


def main():
    ap = argparse.ArgumentParser(description="Weight address logic in a flat netlist.")
    ap.add_argument("netlist")
    ap.add_argument("--genus", help="writes here the Tcl script for Genus (legacy interface)")
    args = ap.parse_args()

    cells = cnb.parse(args.netlist)
    areas = cnb.read_areas(cnb.PLATFORM_LIB)
    driver = {}
    for i, (typ, name, conns) in enumerate(cells):
        for pin, nets in conns.items():
            if pin in cnb.OUT_PINS or pin.startswith("A_DOUT"):
                for n in nets:
                    driver[n] = i

    def is_endpoint(i):
        typ = cells[i][0]
        return bool(cnb.FLOP_RE.match(typ)) or typ.startswith("RM_IHPSG13") or typ.startswith("sg13g2_IOPad")

    # starting points: the wires on the A_ADDR pins of the weight macros
    start = set()
    for typ, name, conns in cells:
        if typ.startswith("RM_IHPSG13") and ".snn_lp_i.weight_mem." in name:
            start.update(conns.get("A_ADDR", []))
    if not start:
        sys.exit("no weight macro found (snn_lp_i.weight_mem.*)")

    # backward traversal, with the mask of the source classes for each gate
    mask = {}

    def cone_mask(i0):
        stack = [(i0, False)]
        while stack:
            i, done = stack.pop()
            if i in mask and not done:
                continue
            typ, name, conns = cells[i]
            ins = [driver[n] for pin, nets in conns.items()
                   if pin not in cnb.OUT_PINS and not pin.startswith("A_DOUT")
                   for n in nets if n in driver]
            if not done:
                mask[i] = 0                       # placeholder: breaks possible cycles
                stack.append((i, True))
                for j in ins:
                    if not is_endpoint(j) and j not in mask:
                        stack.append((j, False))
            else:
                m = 0
                for j in ins:
                    m |= source_class(cells[j][1]) if is_endpoint(j) else mask.get(j, 0)
                mask[i] = m

    for n in start:
        j = driver.get(n)
        if j is not None and not is_endpoint(j):
            cone_mask(j)

    groups = defaultdict(list)
    for i, m in mask.items():
        if m & STACK and m & (CNT | CFG):
            g = "somma_finale"
        elif m & STACK:
            g = "spike"
        elif m & (CNT | CFG) and not m & OTHER:
            g = "moltiplicatori"
        elif m & (CNT | CFG):
            g = "somma_finale"
        else:
            g = "altro"
        groups[g].append(i)

    print(f"{args.netlist}")
    print(f"logic upstream of the A_ADDR pins of the weight memories: {len(mask)} cells\n")
    print(f"{'group':<16} {'cells':>7} {'area um^2':>11}")
    for g in ("moltiplicatori", "somma_finale", "spike", "altro"):
        ids = groups.get(g, [])
        a = sum(areas.get(cells[i][0], 0.0) for i in ids)
        print(f"{g:<16} {len(ids):>7} {a:>11.0f}")

    if args.genus:
        os.makedirs(os.path.dirname(os.path.abspath(args.genus)), exist_ok=True)
        with open(args.genus, "w") as f:
            f.write("# Power of the weight address logic, per group.\n"
                    "# To be run in Genus (legacy interface) AFTER read_netlist / read_spef / read_vcd:\n"
                    f"#     source {os.path.basename(args.genus)}\n"
                    f"# Generated by tools/weight_addr_cone.py on {args.netlist}\n\n")
            for g in ("moltiplicatori", "somma_finale", "spike", "altro"):
                ids = groups.get(g, [])
                if not ids:
                    continue
                f.write(f"set names_{g} {{\n")
                for i in ids:
                    f.write(f"  {{{cells[i][1]}}}\n")
                f.write("}\n")
                f.write(f"set insts_{g} {{}}\n"
                        f"foreach n $names_{g} {{\n"
                        f"    set o [find / -instance $n]\n"
                        f"    if {{[llength $o] == 1}} {{ lappend insts_{g} $o }}\n"
                        f"}}\n"
                        f"puts \"### {g}: [llength $insts_{g}] instances found out of [llength $names_{g}]\"\n"
                        f"report power $insts_{g} > reports/power_addr_{g}.rpt\n\n")
        print(f"\nGenus script: {args.genus}")


if __name__ == "__main__":
    main()
