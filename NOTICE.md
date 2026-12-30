# Hornet notices

This repository is a core of its own, under the GNU General Public License, version 3 or later, as its files say.
From elsewhere it has:

| File | What | Terms |
|---|---|---|
| `rtl/mister/sdram/sdram.sv`, `sim/common/` | Sorgelig's SDRAM controller for MiSTer, extended, and the memory's models for the benches (`PROVENANCE.md` beside them) | GPL 3 or later |
| `rtl/mister/ascal_hornet.vhd` | MiSTer's scaler, `sys/ascal.vhd` (Avalon Scaler, TEMLIB), with more registers | The author's: freely distributed and used for any purpose, as its header says; our changes GPL 3 or later |
| `rtl/pinedra/` | `input_bridge.sv` and `sync_fifo.sv` of Pinedra GPU SPEC VR2, unmodified | LGPL 3 (`COPYING.LESSER` beside them) |
| `framework/` | Pinedra GPU's own framework, `fpga/own/` at `1845ca7`, and its `rtl/core/scanout.sv`, changed for this board (`README.md` beside them says where) | GPL 3 |
| `framework/ip/` | The clock, PLL reconfiguration and HPS blocks as Intel's tools generate them. One more file is made from the Quartus installation's at each build | Intel terms in the file headers: use for programming Intel logic devices |
| `rtl/pll.v`, `rtl/pll.qip`, `rtl/pll/` | The clock block as Intel's tools generate it | Intel terms in the file headers: use for programming Intel logic devices |

`build.sh` downloads MiSTer's framework (`sys/`, from `Template_MiSTer`), which keeps its own licences.

Imported from [Pinedra GPU pull request #64](https://github.com/catallo/pinedra-gpu/pull/64), [original source tree](https://github.com/catallo/pinedra-gpu/tree/8f463020d72c3c4682c9354d9febc6f87c5205e4/variants/hornet).
