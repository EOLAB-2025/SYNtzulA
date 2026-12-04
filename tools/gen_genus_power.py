#!/usr/bin/env python3
"""
gen_genus_power.py - prepares the package for the power estimate with Genus.

Adapted from SYNtzulu-Conv/scripts/gen_genus_power.py. It puts together what Genus
needs to run report_power on the post-layout netlist, in a self-contained tree + zip:

    SYNtzulA_<Dual|Quad>Core_<variant>/       <- same name as the ORFS results folder
        power_inference.tcl     <- Genus script, inference window
        power_idle.tcl          <- Genus script, idle window (if measured)
        README.txt
        lib/                    <- the .lib files of the chosen corner, only the needed ones
        netlist/                <- 6_final.v / .sdc / .spef
        vcd/                    <- the VCD of the post-layout simulation (tb_<core>_core_PL.vcd)
        power_windows.txt       <- the windows measured by the testbench

The windows come from sim/results/<app>/power_windows.txt, written by the testbench
(sim/tb/Ihp_chip_tb.v, "POWER WINDOWS" section) during the simulation:

    make simulate_service_ihp_quad_core_PostLayout POWER=1 SKIP_BOOT=1
    make genus_power CORE=quad

TIME UNITS. power_windows.txt is in NANOSECONDS (the tb prints with $realtime and
`timescale 1ns/1ps). The VCD instead has "$timescale 1ps", and read_vcd -start_time/-end_time
wants the units of the VCD. Hence ns -> ps, x1000. Getting this factor wrong gives no
error: Genus takes a window 1000 times shorter and reports a plausible but
meaningless power.
"""

import argparse
import os
import re
import shutil
import subprocess
import sys
from decimal import Decimal

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

ORFS_RESULTS = os.environ.get("ORFS_RESULTS", "/home/luca/OpenROAD-flow-scripts_new/flow/results/ihp-sg13g2")
CORE_DIR = {"dual": "SYNtzulA_DualCore", "quad": "SYNtzulA_QuadCore"}
PLATFORM_LIB = os.environ.get("PLATFORM_LIB", "/home/luca/OpenROAD-flow-scripts_new/flow/platforms/ihp-sg13g2/lib")

DESIGN_TOP = "service_ihp_chip"        # DESIGN_NAME in ORFS_setup/config_*_core.mk

# Scope of the DUT inside the VCD. Genus wants the INSTANCE NAME, not the full
# hierarchical path: with the path (servant_tb.servant_sim_i.service_ihp_top.service_ihp_chip) it does not hook
# anything and - without giving an error - annotates 0% of the nets, computing the power on
# default activity. The symptom is that idle and inference give the same number.
VCD_SCOPE = "service_ihp_chip"

# Corner -> suffix of the .lib files. The std cells, the IOs and the RAM macros have a
# different naming for the voltage, so each family has its own pattern.
CORNERS = {
    "typ":  {"std": "typ_1p20V_25C",   "io": "typ_1p2V_3p3V_25C",   "ram": "typ_1p20V_25C"},
    "slow": {"std": "slow_1p08V_125C", "io": "slow_1p08V_3p0V_125C", "ram": "slow_1p08V_125C"},
    "fast": {"std": "fast_1p32V_m40C", "io": "fast_1p32V_3p6V_m40C", "ram": "fast_1p32V_m55C"},
}


def die(msg):
    print(f"[gen_genus_power] ERROR: {msg}", file=sys.stderr)
    sys.exit(1)


def read_windows(path):
    """
    power_windows_pl.txt -> dict name -> nanoseconds as Decimal.

    Decimal and not float on purpose. The tb prints with %0.3f, i.e. ns with three
    decimals = ps resolution, and from here one gets to the integers in ps that
    end up in read_vcd. With Decimal the conversion is exact by construction:
    there is no case in which a .951 becomes .950999... and then one ps of
    difference on the start instant. With these orders of magnitude (1e10 ps,
    11 digits) float would be enough too, but here exactness costs nothing.
    """
    if not os.path.exists(path):
        die(f"{os.path.relpath(path, REPO)} does not exist.\n"
            f"  The windows are written by the testbench during the post-layout simulation:\n"
            f"      make simulate_service_ihp_<core>_core_PostLayout POWER=1 SKIP_BOOT=1")

    w = {}
    for line in open(path):
        parts = line.split()
        if len(parts) == 2:
            w[parts[0]] = Decimal(parts[1])

    for k in ("start_idle", "end_idle", "start_inference", "end_inference"):
        if k not in w:
            die(f"{path}: the '{k}' line is missing")
    # The tb initializes to -1 and overwrites only when the window really closes.
    # The inference must always be there; the idle is missing when the firmware does not use the
    # clock gating (iEEG application): in that case only the inference script is generated.
    if w["start_inference"] < 0:
        die("inference window never measured: did the simulation stop too early?")
    w["has_idle"] = w["start_idle"] >= 0
    pairs = [("start_inference", "end_inference")] + ([("start_idle", "end_idle")] if w["has_idle"] else [])
    for a, b in pairs:
        if w[b] <= w[a]:
            die(f"{a}={w[a]} >= {b}={w[b]}: invalid window")

    return w


def ns_to_ps(ns):
    """
    ns -> INTEGER ps, which are the units of the VCD ($timescale 1ps).

    read_vcd does not accept a number with the decimal point, and anyway a fractional
    instant would make no sense: the ps is already the resolution of the dump. The
    return value is an int, so the f-string that composes the script cannot
    reintroduce a '.' by mistake.
    """
    ps = Decimal(ns) * 1000
    if ps != ps.to_integral_value():
        die(f"{ns} ns = {ps} ps is not an integer: the VCD has ps resolution, "
            f"a fractional instant cannot be represented")
    return int(ps)


def collect_libs(netlist, corner):
    """
    I derive the .lib files from the macros actually instantiated in the netlist, not from
    a fixed list: if the design changes memories, the package follows by itself.
    A hardcoded list would have silently gone out of sync, and Genus on a missing
    lib just leaves the cell without a power model.
    """
    sfx = CORNERS[corner]

    # \w+ GREEDY, and the module name is taken in full. The macros are called
    # RM_IHPSG13_1P_1024x16_c2_bm_bist: a regex that anchors to the "_c<digit>"
    # cuts off the trailing "_bm_bist" and builds paths of non-existent libs.
    #
    # A single pass over the file, which here is ~21 MB: the macros are at the beginning
    # but the pads of the ring are at the end, so reading only a piece of it means
    # missing the IOs and being left without their lib.
    macro_re = re.compile(r"^\s*(RM_IHPSG13_\w+)\s")
    pad_re   = re.compile(r"^\s*sg13g2_IOPad\w*\s")

    names, has_pads = set(), False
    with open(netlist) as f:
        for line in f:
            m = macro_re.match(line)
            if m:
                names.add(m.group(1))
            elif pad_re.match(line):
                has_pads = True

    libs = [f"{PLATFORM_LIB}/sg13g2_stdcell_{sfx['std']}.lib"]

    # The IOs are needed: the post-layout netlist includes the pad ring (soc.v
    # instantiates it). Note that the ORFS LIB_FILES does NOT contain the IO lib, so
    # this one cannot be derived from the flow config.
    if has_pads:
        libs.append(f"{PLATFORM_LIB}/sg13g2_io_{sfx['io']}.lib")

    for macro in sorted(names):
        libs.append(f"{PLATFORM_LIB}/{macro}_{sfx['ram']}.lib")

    missing = [l for l in libs if not os.path.exists(l)]
    if missing:
        die("missing libs for corner '%s':\n  %s" % (corner, "\n  ".join(missing)))

    return libs


def check_freshness(netlist, vcd, windows_file):
    """
    The easiest way to get it wrong here is to mix pieces of different runs: a
    netlist resynthesized after the simulation, or yesterday's VCD with today's
    windows. Neither of the two gives an error, they give wrong numbers. So I warn.
    """
    warn = []
    t_net, t_vcd, t_win = (os.path.getmtime(p) for p in (netlist, vcd, windows_file))

    if t_net > t_vcd:
        warn.append("the netlist is MORE RECENT than the VCD: the VCD comes from another "
                    "netlist, the instants do not match")
    if abs(t_vcd - t_win) > 3600:
        warn.append("VCD and power_windows.txt are more than one hour apart: "
                    "they probably belong to two different simulations")
    return warn


def genus_script(libs, vcd_name, scope, t0_ps, t1_ps, label, win_ns):
    lib_list = " ".join(f"lib/{os.path.basename(l)}" for l in libs)
    return f"""\
# ---------------------------------------------------------------------------
#  report_power - {label} window
#
#  Window taken from sim/results/*/power_windows.txt:
#      {win_ns[0]:.3f} ns .. {win_ns[1]:.3f} ns   ({win_ns[1] - win_ns[0]:.3f} ns)
#  converted into the units of the VCD ($timescale 1ps), hence x1000.
#
#      genus -files power_{label}.tcl
# ---------------------------------------------------------------------------

#  To be pasted at the Genus prompt, from the directory that contains lib/ netlist/
#  vcd/ reports/.
# ---------------------------------------------------------------------------

::legacy::set_attribute library {{{lib_list} }} /
::legacy::set_attribute lp_power_unit mW

read_netlist -top {DESIGN_TOP} netlist/6_final.v
read_sdc netlist/6_final.sdc
read_spef netlist/6_final.spef

read_vcd -static -vcd_scope {scope} vcd/{vcd_name} \\
         -start_time {t0_ps} -end_time {t1_ps}

report_power
report_power > reports/power_{label}.rpt
"""


README = """\
Package for the power estimate with Genus - {core} core, {app}, ORFS variant {variant}, corner {corner}.

    genus -files power_inference.tcl
    genus -files power_idle.tcl        (present only if the idle window has been measured)
    genus -files power_spi.tcl
    genus -files power_uart.tcl

They must be run from the root of this tree: the paths inside the scripts are
relative (lib/, netlist/, vcd/).

CONTENTS
    power_inference.tcl   inference window: the network, from the first enable to the outputs written
    power_idle.tcl        window with the clock stopped (general clock gating active)
    power_spi.tcl         reading of the sample from the flash (chip select low)
    power_uart.tcl        sending of the result on the UART
    lib/                  {nlib} .lib, corner {corner}
    netlist/              6_final.v .sdc .spef  (post detailed route + fill)
    vcd/                  {vcd}
    reports/              empty: power_idle.rpt and power_inference.rpt end up here

Each script prints report_power on screen AND writes it in reports/, so that the two
windows can be compared afterwards without digging up the stdout of the session.

WINDOWS (from sim/results/{app}/power_windows.txt)
{windows}
    In the scripts they are in ps, the units of the VCD ($timescale 1ps): x1000.

    Inference: from the first enable that reaches the SNN (valid_bin, first group of spikes
    delivered by the encoding) to the last pulse of output_buffer_wr_en (outputs
    written). It is the work of the network alone: it does not include reading of the sample,
    encoding and sending of the result on the UART.
    Idle: gate_general = 0, i.e. clock stopped by the general clock gating.
    SPI: chip select of the flash low, the last read before the inference.
    UART: from the first start bit to the end of the last byte of the result.
    "active" is reported only for reference: the whole period with the clock on between
    two idles (inference + sending on the UART).

VCD SCOPE
    {scope}
    It is the instance of the chip inside the testbench, i.e. the hierarchy that
    corresponds to the top '{top}' of the netlist.
"""


def main():
    ap = argparse.ArgumentParser(description="Prepares the Genus package for report_power.")
    # Mandatory, without default: pointing to the wrong variant does not produce
    # an error but a plausible and wrong package.
    ap.add_argument("--variant", required=True, help="ORFS variant (mandatory)")
    ap.add_argument("--core", required=True, choices=sorted(CORE_DIR), help="dual or quad (mandatory)")
    ap.add_argument("--app", default="emg", help="application (default emg)")
    ap.add_argument("--corner", default="typ", choices=sorted(CORNERS), help="corner of the .lib files")
    ap.add_argument("--vcd", default=None, help="post-layout VCD (default tb_<core>_core_PL.vcd in the root of the repo)")
    # The scope is the easiest thing to get wrong here, and when it is wrong Genus does NOT
    # give an error: it annotates 0% of the nets and computes the power on default
    # activity, i.e. two identical reports for idle and inference. Parametric so that
    # another form can be tried without touching up the tcl files by hand.
    ap.add_argument("--vcd-scope", default=VCD_SCOPE,
                    help=f"scope of the DUT inside the VCD (default {VCD_SCOPE}); "
                         f"if the annotation stays at 0%% try the full path "
                         f"'servant_tb.servant_sim_i.service_ihp_top.service_ihp_chip'")
    ap.add_argument("--outdir", default=None, help="where to build the tree (default genus_scripts/, contents ignored by git)")
    ap.add_argument("--no-zip", action="store_true", help="do not create the zip")
    ap.add_argument("--zip-level", default="1", help="zip compression 1..9 (default 1: the VCDs are huge)")
    args = ap.parse_args()

    res = os.path.join(ORFS_RESULTS, CORE_DIR[args.core], args.variant)
    netlist = os.path.join(res, "6_final.v")
    sdc     = os.path.join(res, "6_final.sdc")
    spef    = os.path.join(res, "6_final.spef")
    for p in (netlist, sdc, spef):
        if not os.path.exists(p):
            die(f"{p} does not exist: variant {args.variant} did not reach 6_final.")

    vcd = args.vcd or os.path.join(REPO, f"tb_{args.core}_core_PL.vcd")
    if not os.path.exists(vcd):
        die(f"{vcd} does not exist.\n"
            f"  It is produced by 'make simulate_service_ihp_{args.core}_core_PostLayout POWER=1'.")

    win_file = os.path.join(REPO, "sim", "results", args.app, "power_windows.txt")
    w = read_windows(win_file)
    libs = collect_libs(netlist, args.corner)

    warns = check_freshness(netlist, vcd, win_file)

    outdir = args.outdir or os.path.join(REPO, "genus_scripts")
    os.makedirs(outdir, exist_ok=True)
    stage = os.path.join(outdir, f"{CORE_DIR[args.core]}_{args.variant}")
    if os.path.exists(stage):
        shutil.rmtree(stage)
    # reports/ must be created here: "report_power > reports/..." does not create the directory
    # by itself and would fail at the end of the run, i.e. after having already spent all the time.
    for sub in ("lib", "netlist", "vcd", "reports"):
        os.makedirs(os.path.join(stage, sub))

    # Symlinks instead of copies: the VCD alone weighs a few GB and copying it to then
    # zip it means writing it twice. zip by default follows the links and
    # archives the content, so the zip stays self-contained.
    for l in libs:
        os.symlink(l, os.path.join(stage, "lib", os.path.basename(l)))
    for p in (netlist, sdc, spef):
        os.symlink(p, os.path.join(stage, "netlist", os.path.basename(p)))
    os.symlink(os.path.abspath(vcd), os.path.join(stage, "vcd", os.path.basename(vcd)))
    shutil.copy(win_file, os.path.join(stage, "power_windows.txt"))

    specs = [("inference", w["start_inference"], w["end_inference"])]
    if w["has_idle"]:
        specs.append(("idle", w["start_idle"], w["end_idle"]))
    else:
        warns.append("idle window not measured (does the firmware not use the clock gating?): "
                     "only power_inference.tcl generated")
    # SPI (reading of the sample) and UART (sending of the result): present if measured
    for label in ("spi", "uart"):
        t0, t1 = w.get(f"start_{label}", -1), w.get(f"end_{label}", -1)
        if t0 >= 0 and t1 > t0:
            specs.append((label, t0, t1))
        else:
            warns.append(f"{label} window not measured: power_{label}.tcl not generated")
    for label, t0, t1 in specs:
        script = genus_script(libs, os.path.basename(vcd), args.vcd_scope,
                              ns_to_ps(t0), ns_to_ps(t1), label, (t0, t1))
        open(os.path.join(stage, f"power_{label}.tcl"), "w").write(script)

    win_lines = ""
    for label, t0, t1 in specs + ([("active", w["start_active"], w["end_active"])] if w.get("start_active", -1) >= 0 else []):
        win_lines += f"    {label:<10}  {t0:>16.3f} ns .. {t1:>16.3f} ns    duration {t1 - t0:>12.3f} ns\n"
    open(os.path.join(stage, "README.txt"), "w").write(README.format(
        core=args.core, app=args.app, variant=args.variant, corner=args.corner, nlib=len(libs),
        vcd=os.path.basename(vcd), scope=args.vcd_scope, top=DESIGN_TOP, windows=win_lines))

    print(f"[gen_genus_power] tree: {os.path.relpath(stage, REPO)}")
    print(f"  corner {args.corner}, {len(libs)} lib, top {DESIGN_TOP}, scope {args.vcd_scope}")
    for label, t0, t1 in specs:
        print(f"  {label:<10} {t0:16.3f} .. {t1:16.3f} ns  ->  "
              f"{ns_to_ps(t0)} .. {ns_to_ps(t1)} ps")
    print(f"  VCD {os.path.basename(vcd)}  ({os.path.getsize(vcd) / 2**30:.1f} GiB)")

    for msg in warns:
        print(f"  WARNING: {msg}")

    if args.no_zip:
        return

    zpath = stage + ".zip"
    if os.path.exists(zpath):
        os.remove(zpath)
    print(f"[gen_genus_power] zip in progress ({os.path.basename(zpath)}), "
          f"with the VCD it takes a few minutes...")
    subprocess.run(["zip", f"-{args.zip_level}", "-r", os.path.basename(zpath),
                    os.path.basename(stage)],
                   cwd=outdir, check=True, stdout=subprocess.DEVNULL)
    print(f"[gen_genus_power] {os.path.relpath(zpath, REPO)}  "
          f"({os.path.getsize(zpath) / 2**30:.2f} GiB)")


if __name__ == "__main__":
    main()
