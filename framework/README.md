# Pinedra's framework for Hornet's CG board

Revision `HornetPF` (`HornetPF.qsf`, top level `hornet_top`): the core without MiSTer's `sys/`. `KonamiHornet.qsf` still
builds the one with it.

The files come from Pinedra GPU (github.com/catallo/pinedra-gpu), `fpga/own/` at `1845ca7`, GPL 3; section numbers in
their comments are of its `doc/FRAMEWORK_INTERFACE.md`. `ip/` is the output of Intel's generator under Intel's terms, as the
files' headers say (Pinedra GPU's `NOTICE.md`). Why, and what is lost against `sys/`: `docs/FRAMEWORK_STUDY.md` in the core's own repository.

The changes here were made by someone who has read `sys/`, which Pinedra's authors have not. Nothing here is meant for
upstream; if any of it is ever offered there, that has to be said with it.

| File | Change |
|---|---|
| `hornet_top.sv` | from `pinedra_top.sv`: this board, 64 MHz, SDRAM, the picture writer and the scanout on memory port 0, and the choice of the analog picture |
| `conf_rom.sv` | written new: the menu text from parameters |
| `ctl_core.sv` | the menu text's parameters |
| `hps_ports.sv` | port 0's write side |
| `vid_fetch.sv`, `vid_scale.sv` | a line that is shown before it was read is reported; the stored picture is 3 bytes a pixel, which is also what MiSTer's main program reads for its screenshots |
| `vid_geom.sv` | the picture's ratio is given, not taken from the framebuffer's shape |
| `vid_meter.sv` | 64 MHz, pixels counted by their enable, W10 and W14 to the nearest 16 clocks so that main gets exactly 64 MHz |
| `scanout.sv` | Pinedra GPU's `rtl/core/scanout.sv`: at 64 MHz, with the visible area (its header) |
| `scan_port.sv`, `sync_move.sv` | written new: the scanout's way to the stored picture; the game's raster with its syncs moved |
| `ip/yc_sin.mif` | from `mk_yc_sin.py` |
| `ip/core_pll_u.v` | 64 MHz, the same at 180 degrees, 51.2 MHz |
| `ip/intel.qip`, `pre_flow.tcl` | `pll_core_one.v` is made at the start of a build, by `pre_flow.tcl` in place of `ip/pll_one.sh` |

`rtl/mister/pic_writer.sv` stores the scanout's picture. The rest is as it came.

Benches: `sim/frame_tb/run.sh`, `sim/frame_tb/run.sh top`, `sim/scan_tb/run.sh`, `sim/move_tb/run.sh`, `sim/yc_tb/run.sh`. Pinedra GPU's own benches need `automatic` before variables that are
declared with a value inside an `always` or `initial` block: Verilator 5.050 sets those once only.
