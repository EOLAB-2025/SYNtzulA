# Simulation

All simulations use the same testbench, `sim/tb/Ihp_chip_tb.v`, with Icarus Verilog. The
testbench contains:

- the chip top (`service_ihp_top`, which instantiates `service_ihp_chip`, the chip with its pads);
- an SPI flash model (`sim/tb/flash_spi_sim.sv`) that reads `sim/mem/<app>/flash.txt`;
- a UART sender that uploads the firmware (`firmware/build/exe_ROM.txt`);
- a UART decoder for the bytes sent by the chip (`sim/tb/uart_decoder.v`);
- the check of the inferences against `sim/target/<app>/snn_inference.txt`.

The testbench clock is 22.5 MHz by default (`CLK_MHZ`); the SPI clock is twice that (45 MHz) and synchronous with it. The timer clock is 12.2 kHz for iEEG and 10 kHz for sEMG by default (`TIMER_KHZ`). The simulation stops
after 700 ms of simulated time, or earlier with `POWER=1`.

## Targets

| Target | Design simulated |
|---|---|
| `simulate_dual_core`, `simulate_quad_core` | RTL |
| `simulate_service_ihp_dual_core_PostSintesi`, `simulate_service_ihp_quad_core_PostSintesi` | Post-synthesis netlist (`1_synth.v` from ORFS) |
| `simulate_service_ihp_dual_core_PostLayout`, `simulate_service_ihp_quad_core_PostLayout` | Post-layout netlist (`6_final.v` from ORFS) |

### Selecting the application

Every target takes the application, sEMG by default:

```bash
make simulate_quad_core              # sEMG
make simulate_quad_core IEEG         # iEEG
make simulate_quad_core APP=ieeg     # same
```

The application selects:

- the firmware (`firmware/applications/sEMG` or `IEEG`), rebuilt at every run;
- the flash with weights and samples (`sim/mem/<app>/flash_<core>_core.txt`, copied to `flash.txt`);
- the reference outputs (`sim/target/<app>/`) and the results folder (`sim/results/<app>/`);
- the preload file of encoding memory 2 (`sim/mem/emg/delta.txt` or `sim/mem/ieeg/thr.txt`).

## Options

| Variable | Default | Applies to | Effect |
|---|---|---|---|
| `APP` | `emg` | all | Application: `emg` or `ieeg` |
| `RISCV` | `/opt/riscv32/bin` | all | Folder of the RISC-V toolchain |
| `FAST_UART` | 1 | RTL | 1: UART at about 2 Mbaud in simulation; 0: chip speed |
| `SKIP_BOOT` | 0 | all | 1: write the firmware straight into the RAM, skip the UART upload |
| `CLK_MHZ` | 22.5 | all | Frequency of the system clock of the testbench. The UART timings of the testbench follow it. The SPI clock is twice this frequency. |
| `TIMER_KHZ` | 12.2 (iEEG), 10 (sEMG) | all | Frequency of the timer clock. Timer period = `TIME` cycles: iEEG, `TIME` = 1 at 12.2 kHz, one sample per timer clock cycle (82 us); sEMG, `TIME` = 50 at 10 kHz, one sample every 5 ms. |
| `VCD` | 0 | netlist | 1: write the waveform file. RTL targets always write it. |
| `POWER` | 0 | netlist | 1: record the power windows, see below |
| `WINDOW` | 2 | netlist | Which inference to use for the power windows |
| `HEARTBEAT` | – | netlist | Print the simulated time every `<ns>` nanoseconds |
| `ORFS_VARIANT` | from the ORFS config | netlist | ORFS run to take the netlist from |
| `PS_SRC` | `1_synth.v` | post-synthesis | File taken from the ORFS results folder |
| `OPENROAD_PATH` | see Makefile | netlist | OpenROAD Flow Scripts checkout |

## Result files

| File | Content |
|---|---|
| `sim/results/<app>/snn_inference.txt` | Output potentials of the first two output neurons, one inference per line |
| `sim/results/<app>/encoded_input.txt` | Spikes produced by the encoding |
| `sim/results/<app>/power_windows.txt` | Power windows (with `POWER=1`) |
| `tb_<core>_core_rtl.vcd` | RTL waveform |
| `tb_<core>_core_PS.vcd`, `tb_<core>_core_PL.vcd` | Netlist waveforms (with `VCD=1` or `POWER=1`) |

The reference files in `sim/target/<app>/` come from the bit-accurate Python model. See
[Training](training.md).

## Gate-level simulation

The post-layout netlists are in the repository (`ORFS_netlists/final_layout/<Dual|Quad>Core.v`,
as written by OpenROAD), so the post-layout simulation works without running the back-end flow.
The post-synthesis netlists are not: they are copied out of the OpenROAD Flow Scripts results,
so the flow must have been run for that variant (see [Physical design](physical_design.md)).

```
$(OPENROAD_PATH)/flow/results/ihp-sg13g2/SYNtzulA_<Dual|Quad>Core/<variant>/1_synth.v  -> ORFS_netlists/post_synthesis/<Dual|Quad>Core.v
$(OPENROAD_PATH)/flow/results/ihp-sg13g2/SYNtzulA_<Dual|Quad>Core/<variant>/6_final.v  -> ORFS_netlists/final_layout/<Dual|Quad>Core.v
```

- Post-layout: if the ORFS results hold a `6_final.v` for the variant, it replaces the netlist in
  the repository; otherwise the netlist in the repository is used. If the ORFS run was started
  but has not finished (no `6_final.v` yet), the target stops with an error, because the netlist
  in the repository may belong to an older layout: `USE_REPO_NETLIST=1` forces it.
- The netlists are compiled as OpenROAD wrote them. The memory of the encoding (deltas or
  initial thresholds of the selected application) is preloaded by the testbench.
- `<variant>` is the `FLOW_VARIANT` of the configuration installed in ORFS by the last
  `make setup_orfs`. Pass `ORFS_VARIANT=<name>` to use another run.
- After the copy, a `sed` command adds the preload file to encoding memory 2 (instance
  `encoding_slot_i.mem64`), because the synthesized netlist has no initial contents.
- The netlist is simulated with the behavioural models of the SRAM macros
  (`rtl/behavioural_ihp/`) and the standard-cell and I/O models (`ORFS_netlists/std_cells/`).
- Netlist simulations are slow. The waveform is off by default; `HEARTBEAT=1000000` prints one
  line per simulated millisecond.

### Netlist without the ABC buffers

The quad-core flow removes the buffers inserted by ABC at floorplan (`REMOVE_ABC_BUFFERS`), but
they are still in `1_synth.v`. To simulate a lighter netlist, write it from the floorplan
database and pass it with `PS_SRC`:

```bash
# in openroad, inside the results folder of the run
read_db 2_1_floorplan.odb
write_verilog 2_1_floorplan.v
```

```bash
make simulate_service_ihp_quad_core_PostSintesi PS_SRC=2_1_floorplan.v
```

## Power estimation with Genus

The power estimation uses the post-layout netlist and the activity of a post-layout simulation.

1. Run the post-layout simulation in power mode:

   ```bash
   make simulate_service_ihp_quad_core_PostLayout POWER=1 SKIP_BOOT=1
   ```

   The testbench measures four windows around inference number `WINDOW` (default 2; the first
   inference also includes the loading of the weights):

   | Window | Interval |
   |---|---|
   | inference | The network clock is on |
   | idle | Everything off, waiting for the next timer interrupt |
   | SPI | Transfer of one sample from the flash |
   | UART | Transmission of the results |

   It records only the interval that contains these windows in the VCD, writes their start and
   end times to `sim/results/<app>/power_windows.txt` and stops.

2. Build the Genus package:

   ```bash
   make genus_power CORE=quad              # add IEEG for the iEEG application, CORNER=slow|fast for other corners
   ```

   `tools/gen_genus_power.py` creates `genus_scripts/SYNtzulA_<Dual|Quad>Core_<variant>/` and a zip file
   with one Genus script per window (`power_inference.tcl`, `power_idle.tcl`, `power_spi.tcl`,
   `power_uart.tcl`), the liberty files of the corner, the final netlist, SDC and SPEF, the VCD
   and the window file. It warns when these files do not belong to the same run.

3. Run Genus on the package, for example `genus -files power_inference.tcl`.

The script has default paths for the ORFS results and the platform libraries. Override them
with the environment variables `ORFS_RESULTS` and `PLATFORM_LIB`.

## Waveform save files (`sim/gtkw/`)

| File | Use |
|---|---|
| `clocks_rtl.gtkw`, `clocks_PS.gtkw`, `clocks_PL.gtkw` | Gated clocks in RTL, post-synthesis and post-layout simulations |
| `clocks_rtl_full.gtkw` | RTL: the same view as `clocks_rtl.gtkw` with every signal (SPI lines, encoding and wake-up details, UART); `clocks_rtl.gtkw` shows the 12 essential ones |
| `read_potentials_rtl.gtkw` | RTL: the processor reading the output potentials |

---
Previous: [Register map](register_map.md) · Next: [Physical design](physical_design.md) · [Index](README.md)
