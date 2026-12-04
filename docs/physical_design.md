# Physical design

The back-end flow (synthesis, floorplan, placement, clock tree, routing) uses
[OpenROAD Flow Scripts](https://github.com/The-OpenROAD-Project/OpenROAD-flow-scripts) (ORFS)
on the IHP SG13G2 platform. The design top is `service_ihp_chip`, the chip with its I/O pads.

## Files

```
ORFS_setup/
  config_dual_core.mk        flow configuration, dual core
  config_quad_core.mk        flow configuration, quad core
  dual_core/                 constraint_dual_core.sdc, placement_dual_core.cfg, pdn_dual_core.tcl, pad_dual_core.tcl
  quad_core/                 the same four files for the quad core
  common/                    scripts shared by the two variants (ABC script, flow hooks)
  runs/                      configuration of every run, saved by setup_orfs
```

## Setup and run

```bash
make setup_orfs OPENROAD_PATH=/path/to/OpenROAD-flow-scripts
```

This creates `flow/designs/ihp-sg13g2/SYNtzulA/` in the ORFS checkout and copies:

- `config_dual_core.mk` and `config_quad_core.mk`, with the placeholder `SUB` replaced by the
  absolute path of this repository's `rtl/` folder;
- the folders `dual_core/`, `quad_core/` and `common/`.

It also saves each configuration as `config_<DESIGN_NICKNAME>_<FLOW_VARIANT>.mk` in two places:
the results folder of the run in ORFS and `ORFS_setup/runs/` in this repository. ORFS does not
keep the configuration a run was made with. A saved copy is overwritten when `setup_orfs` runs
again with the same `FLOW_VARIANT`, so **change `FLOW_VARIANT` whenever the settings change**.

Then run the flow from ORFS:

```bash
cd /path/to/OpenROAD-flow-scripts/flow
make DESIGN_CONFIG=./designs/ihp-sg13g2/SYNtzulA/config_quad_core.mk        # or config_dual_core.mk
make DESIGN_CONFIG=./designs/ihp-sg13g2/SYNtzulA/config_quad_core.mk gui_final
```

To compare the settings of two runs, diff their files in `ORFS_setup/runs/`.

## Configurations

The two configurations use the same flow settings. They differ only in the floorplan
(die and core area, macro placement, pad ring, number of PDN stripes) and in one extra hold
repair step, used only by the dual core.

| | Dual core | Quad core |
|---|---|---|
| `DESIGN_NICKNAME` | `SYNtzulA_DualCore` | `SYNtzulA_QuadCore` |
| Current `FLOW_VARIANT` | `spike_detection_final` | same |
| Die area (µm) | 2230 × 2285 | 2735 × 2485 |
| Core area (µm) | (285, 285) – (1945, 2000) | (285, 285) – (2450, 2200) |
| `PLACE_DENSITY` | 0.7 | 0.7 |
| `SPI_TO_WB_HOLD_EXTRA` | 0.4 ns | not set |

Shared settings:

| Setting | Value |
|---|---|
| `SETUP_SLACK_MARGIN` / `HOLD_SLACK_MARGIN` | 1 ns / 0.3 ns |
| `REMOVE_ABC_BUFFERS` | 1 |
| `SYNTH_ABC_SCRIPT` | `common/abc_speed_no_wireload.script` |
| Pad nets do-not-touch (`POST_FLOORPLAN_TCL`) | yes |
| `SLEW_MARGIN` / `CAP_MARGIN` | 20 % / 20 % |
| Wire splitting (`REPAIR_HELPERS_TCL`, `MAX_WIRE_LENGTH` 600, `POST_CTS_TCL`, `PRE_GLOBAL_ROUTE`) | yes |
| `SIGNAL_WIRE_RC_LAYER` | Metal3 |
| PDN check (`POST_PDN_TCL`) | disabled |

`VERILOG_FILES` starts with `rtl/define.v`, then the shared SNN files, the variant files, the
memory wrappers, SERV and the SoC. Both configurations add the SRAM macros
`RM_IHPSG13_1P_256x48`, `1P_256x64`, `2P_256x32`, `1P_2048x64` and `1P_1024x64` (typical corner,
1.20 V, 25 °C).

Both layouts close with no routing violations and no setup or hold violations (typical corner):

| | Dual core | Quad core |
|---|---|---|
| Worst setup slack | 0.38 ns | 0.09 ns |
| Worst hold slack | 0.21 ns | 0.14 ns |
| Detailed route | 14 iterations, 44 min | 19 iterations, 60 min |

How the hold margins were found:

- `HOLD_SLACK_MARGIN` 0.2 ns left one hold violation on the quad core (-0.04 ns, in the clock
  gating, from the ungated to the gated branch of `wb_clk`); 0.3 ns closed it.
- On the dual core 0.3 ns left 6 hold violations (worst -0.15 ns), all from the registers of the
  SPI master (`spi_clk` tree) to the registers of the accelerator interface (`wb_clk` tree after
  the general clock gate). The two trees start from two pads and are not balanced with each
  other, and the latency of the gated tree is underestimated before routing.
- Raising `HOLD_SLACK_MARGIN` for the whole design does not work: with 0.7 ns the flow inserted
  5528 hold buffers instead of 554, the wire length went from 2.1 to 7.3 million µm and global
  route failed with congestion.
- `SPI_TO_WB_HOLD_EXTRA` asks for the extra margin only on those paths: at the end of CTS,
  `post_cts_repair.tcl` sets a hold uncertainty between `spi_clk` and `wb_clk`, runs the hold
  repair again (keeping the setup margin) and removes the uncertainty, so the SDC written by the
  flow and the final reports are unchanged. It added 414 hold buffers; the paths between the two
  clocks close with at least 0.45 ns of hold slack.

## Constraints

Both variants (`*/constraint_*_core.sdc`):

- `wb_clk`: 8 ns period (125 MHz). The chip is meant to run at 22.2 MHz, so this leaves a
  large margin.
- `spi_clk`: half the period of `wb_clk` (4 ns), synchronous with `wb_clk`: the paths between
  the two domains are timed on one `spi_clk` period.
- `timer_clk`: 50 µs period (20 kHz), asynchronous to `wb_clk` and `spi_clk`
  (`set_clock_groups -asynchronous`).
- `set_max_fanout 8`.
- No constraints for the gated clocks (they are derived by the tool through the clock gates),
  no I/O delays.

- A 2-cycle multicycle path (setup 2, hold 1) from the `snn_address` register of the
  accelerator interface to the input pins of the weight memories (`weight_mem.mem*` on the quad
  core, `wmem.wmem*` on the dual core). The firmware writes that register only while the SPI is
  idle. The constraint is attached to the flip-flops with `get_cells`, because OpenSTA ignores
  it when it starts from the Q pin. It replaced older `set_max_delay` constraints on the same paths.

## Macro placement

`*/placement_*.cfg` lists, for each SRAM macro, the instance, orientation and position:

- Quad core: input buffer and the two encoding memories, the four weight macros
  (`mem12_0_1024`, `mem12_1024_2048`, `mem34_0_1024`, `mem34_1024_2048`), the four neuron
  state memories and the processor RAM.
- Dual core: input buffer and encoding memories, the two weight macros (`wmem0_2047`,
  `wmem2048_4095`), the two neuron state memories and the processor RAM.

## Pad ring

`*/pad_*_core.tcl` builds the I/O ring with the `sg13g2` pad cells:

- I/O sites `sg13g2_ioSite`, corner cells, I/O fillers, bond pads `bondpad_70x70`.
- Supply: core (`sg13g2_IOPadVdd`, `IOPadVss`) and I/O (`IOPadIOVdd`, `IOPadIOVss`) pads, two
  sets on the north side and two on the south side.
- Signal pads: all on the east side.

## Power distribution

`*/pdn_*_core.tcl`:

- Core ring on TopMetal1/TopMetal2, connected to the pads.
- Metal1 rails for the standard cells.
- A ring on Metal3/Metal4 around each SRAM macro, with TopMetal1 stripes over it.
- TopMetal2 stripes over the core: 10 on the quad core, 7 on the dual core.

## Shared scripts (`ORFS_setup/common/`)

| File | Hook | Purpose |
|---|---|---|
| `abc_speed_no_wireload.script` | `SYNTH_ABC_SCRIPT` | ABC script for synthesis without the liberty wire-load model. The model is chosen by design area in steps; the quad core sits on a step boundary, which made the number of ABC buffers jump between 13k and 40k from one run to the next. |
| `pad_nets_dont_touch.tcl` | `POST_FLOORPLAN_TCL` | Marks the nets between pads and core as do-not-touch, so hold repair cannot insert cells on them. Done in the database, because `write_sdc` drops `set_dont_touch`. |
| `repair_helpers.tcl` | `REPAIR_HELPERS_TCL` | Adds `-max_wire_length` to the `repair_design` calls of ORFS, which never passes it. Without it long nets are never split. |
| `post_cts_repair.tcl` | `POST_CTS_TCL` | `repair_design` with wire splitting and slew/cap margins after CTS, then legalization. With `SPI_TO_WB_HOLD_EXTRA` set, also the extra hold repair on the paths from `spi_clk` to `wb_clk`. |
| `pre_global_route.tcl` | `PRE_GLOBAL_ROUTE` | Looser wire length limit (1000 µm) before global route. |
| `check_pdn.tcl` | `POST_PDN_TCL` | Power grid check after PDN generation. Not used by the current configurations. |

## Required changes to OpenROAD Flow Scripts

The flow was run on ORFS tag `v3.0-2835-geec75094` with the changes below. They are not part of
this repository: apply them to your ORFS checkout before running the quad-core configuration.

1. **`SYNTH_ABC_SCRIPT` hook** in `flow/scripts/synth_preamble.tcl`, after the selection of
   `abc_script`:

   ```tcl
   # Opt-in: SYNTH_ABC_SCRIPT replaces the ABC script selected above
   if {[env_var_exists_and_non_empty SYNTH_ABC_SCRIPT]} {
     puts "Using ABC script from SYNTH_ABC_SCRIPT: $::env(SYNTH_ABC_SCRIPT)"
     set abc_script $::env(SYNTH_ABC_SCRIPT)
   }
   ```

2. **Two hooks in `flow/platforms/ihp-sg13g2/setRC.tcl`**, active only when the variable is set:
   - `SIGNAL_WIRE_RC_LAYER`: overrides the layer of `set_wire_rc -signal` (Metal2 by default).
     On a floorplan dominated by macros the routed wires climb to upper layers, and the Metal2
     estimate is far too optimistic.
   - `REPAIR_HELPERS_TCL`: sources a script that overrides the resizer helper procedures of
     `flow/scripts/util.tcl`. `setRC.tcl` is sourced at the start of every stage, so this is the
     only place that reaches `resize.tcl`.

3. **SRAM liberty files**: the `max_capacitance` values of the `RM_IHPSG13_1P_*` liberty files are
   written in farads while the header declares picofarads. They were corrected.

4. **Dual-port macro**: the GDS, LEF and liberty (typical corner only) of
   `RM_IHPSG13_2P_256x32_c2_bm_bist` were added to the platform. A power estimation at the slow or
   fast corner needs the liberty files of this macro at those corners.

5. **Cosmetic**: two lines commented out.
   - `flow/scripts/open.tcl`: `gui::set_title ...`
   - `flow/scripts/write_ref_sdc.tcl`: `utl::info "FLW" 11 "Path endpoint path count ..."`

Both configurations need changes 1 to 4.

## Saved runs (`ORFS_setup/runs/`)

Quad-core runs, in order. Each one adds to the previous. The first column is the design state
named by the variant; the second is what changed in the configuration file.

| `FLOW_VARIANT` | Design | Configuration change |
|---|---|---|
| `spike_detection_addr_acc` | Spike detection, weight address computed with an accumulator | Setup slack margin 3 ns |
| `..._potential_32` | Membrane potential up to 32 bits, state in dual-port memories | `syntzulu_common` files, `RM_IHPSG13_2P_256x32` macro |
| `..._potential_32_no_abc_buffers` | Same | `REMOVE_ABC_BUFFERS = 1` |
| `..._potential_32_all_gated` | Clock gating of all the blocks | None |
| `..._all_gated_flow_mod` | Same | Pad nets do-not-touch, wire splitting, post-CTS and pre-route repair, setup margin 1 ns |
| `..._flow_mod_margins` | Same | Slew and cap margin 20 %, Metal3 signal RC |
| `..._flow_mod_margins_pot_rd` | Outputs read from the state memories (no output buffer) | `SYNTH_ABC_SCRIPT` |
| `spike_detection_final` | Separate SPI clock pad (`spi_clk`); timer period of `TIME` cycles with a wake-up toggle (`timer_tick`) | Timer clock constraint 20 kHz, asynchronous to the other clocks; the two debug pads (`enb_debug`, `output_buffer_wr_en_debug`) removed; quad core: 180 µm instead of 80 µm between the two weight memories of each column; dual core: `PLACE_DENSITY` 0.7 instead of 0.75; `HOLD_SLACK_MARGIN` 0.3 ns instead of 0.2 ns; dual core: `SPI_TO_WB_HOLD_EXTRA` 0.4 ns |

The last one is the current `config_quad_core.mk`, and the current `config_dual_core.mk` uses the
same variant name (its run is saved as well). The older dual-core run is saved as
`config_SYNtzulA_DualCore_spike_detection.mk`.

## Netlist analysis tools

| Script | Use |
|---|---|
| `tools/compare_netlist_blocks.py --ref <old.v> --new <new.v>` | Compares two flat netlists block by block (cell count and area). Each gate is assigned to an RTL block by its name, its output net, or by tracing its fan-in/fan-out. Cells added by the layout (clock tree, hold and timing buffers, antenna, filler) are counted separately. |
| `tools/weight_addr_cone.py <netlist.v> [--genus out.tcl]` | Isolates the logic that computes the weight memory read address and reports its cells and area. With `--genus` it writes a Tcl script for the power of that logic in Genus. |
| `tools/gen_genus_power.py` | Builds the Genus power estimation package. Called by `make genus_power`, see [Simulation](simulation.md#power-estimation-with-genus). |

The area of each cell is read from the `*typ*.lib` files of the platform (`PLATFORM_LIB`).

---
Previous: [Simulation](simulation.md) · Next: [Known limitations](known_limitations.md) · [Index](README.md)
