#!/usr/bin/env python3
"""
weight_addr_cone.py - isola la logica che calcola l'indirizzo della memoria dei pesi.

In una netlist piatta le porte non hanno il nome del modulo, ma si puo' risalire dai pin
di indirizzo delle macro dei pesi (A_ADDR) all'indietro, fino ai registri: tutto quello
che si attraversa e' la logica dell'indirizzo. Ogni porta viene poi classificata in base
ai registri da cui dipende:

  moltiplicatori  dipende solo da neuron_cnt / layer_counter / registri di configurazione
                  (basi dei layer e neuron_cnt * stride: la parte tolta dall'accumulatore)
  spike           dipende solo dallo stack degli spike (spike_rd_addr: resta com'e')
  somma finale    dipende da entrambi (somma base + spike_rd_addr e selezione: in parte resta)
  altro           accesso esterno ai pesi, BIST, ecc.

Con --genus scrive uno script che, in una sessione Genus con netlist e VCD gia' caricati,
riporta la potenza di ciascun gruppo.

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
    """Classe del registro (o macro) da cui parte un percorso."""
    if ".snn_lp_i.neuron_cnt" in name or ".snn_lp_i.layer_counter" in name or ".snn_lp_i.group_base" in name:
        return CNT
    if ".acc_top.aif." in name and any(k in name for k in (".neuron_", ".snn_input_channels", ".layers")):
        return CFG
    if ".snn_lp_i.stack_" in name:
        return STACK
    return OTHER


def main():
    ap = argparse.ArgumentParser(description="Logica dell'indirizzo dei pesi in una netlist piatta.")
    ap.add_argument("netlist")
    ap.add_argument("--genus", help="scrive qui lo script Tcl per Genus (interfaccia legacy)")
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

    # punti di partenza: i fili sui pin A_ADDR delle macro dei pesi
    start = set()
    for typ, name, conns in cells:
        if typ.startswith("RM_IHPSG13") and ".snn_lp_i.weight_mem." in name:
            start.update(conns.get("A_ADDR", []))
    if not start:
        sys.exit("nessuna macro dei pesi trovata (snn_lp_i.weight_mem.*)")

    # visita all'indietro, con la maschera delle classi di sorgente per ogni porta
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
                mask[i] = 0                       # segnaposto: interrompe eventuali cicli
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
    print(f"logica a monte dei pin A_ADDR delle memorie dei pesi: {len(mask)} celle\n")
    print(f"{'gruppo':<16} {'celle':>7} {'area um^2':>11}")
    for g in ("moltiplicatori", "somma_finale", "spike", "altro"):
        ids = groups.get(g, [])
        a = sum(areas.get(cells[i][0], 0.0) for i in ids)
        print(f"{g:<16} {len(ids):>7} {a:>11.0f}")

    if args.genus:
        os.makedirs(os.path.dirname(os.path.abspath(args.genus)), exist_ok=True)
        with open(args.genus, "w") as f:
            f.write("# Potenza della logica dell'indirizzo dei pesi, per gruppo.\n"
                    "# Da lanciare in Genus (interfaccia legacy) DOPO read_netlist / read_spef / read_vcd:\n"
                    f"#     source {os.path.basename(args.genus)}\n"
                    f"# Generato da tools/weight_addr_cone.py su {args.netlist}\n\n")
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
                        f"puts \"### {g}: [llength $insts_{g}] istanze trovate su [llength $names_{g}]\"\n"
                        f"report power $insts_{g} > reports/power_addr_{g}.rpt\n\n")
        print(f"\nscript Genus: {args.genus}")


if __name__ == "__main__":
    main()
