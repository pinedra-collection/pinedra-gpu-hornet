# The Hornet variant

A core that takes the place of the graphics side of Konami's Hornet board, for a port of its games that runs on the
MiSTer's ARM: Gradius IV, with NBA Play By Play, Teraburst and Thrill Drive on trial. The program there does what the board's
PowerPC 403 and its sound board did. The FPGA has the rest:

| Block | What | Folder |
|---|---|---|
| SHARC | the ADSP-21062 that does the game's geometry, a pipelined core at 51.2 MHz ([`docs/SHARC_V2.md`](docs/SHARC_V2.md)) | `rtl/cpu/` |
| Rasteriser | the part of 3dfx's Voodoo 1 that the games use, at 64 MHz ([`docs/RASTER.md`](docs/RASTER.md)) | `rtl/raster/` |
| Board | the shared RAM, the K037122 tilemap, the video timing and the picture | `rtl/board/` |
| Memory, link | DDR3, SDRAM, the reader of the command ring, the picture stored for HDMI | `rtl/mister/` |
| Framework | Pinedra GPU's own in place of MiSTer's: HDMI and its scaler, the analog picture, sound, pads, the OSD ([`framework/README.md`](framework/README.md)) | `framework/` |

It does not draw with Pinedra GPU's rasteriser. What it shares with it is the way in: the control block, the command
ring, fences, the input ring and the OSD's words, as `doc/CORE.md` has them, with a tag of its own, "PHNT".
`rtl/pinedra/` has two of Pinedra's files, unmodified, from Pinedra GPU SPEC VR2
([`PROVENANCE.md`](rtl/pinedra/PROVENANCE.md)).

- [`docs/INTERFACE.md`](docs/INTERFACE.md): what the ARM and the core say to each other, with a picture of one frame.
- [`docs/HOST_PORT.md`](docs/HOST_PORT.md): the port behind the ring reader, and what the specification leaves open.
- [`docs/HACKS.md`](docs/HACKS.md): where the core is not what the hardware is.

The behaviour follows MAME's Hornet driver, its Voodoo and its SHARC. The core is developed in
[Arcade-KonamiHornet_MiSTer](https://github.com/ppriest/Arcade-KonamiHornet_MiSTer), and the documents and comments
here also name files that are only there: its roadmap, its comparisons with MAME and the benches that need ROM data.
There is no ROM data here, and the core does nothing without the ARM program, which is not here either.

## Building

`./build.sh` compiles `output_files/HornetPF.rbf` with Quartus Prime Lite 17.0.2. `./build.sh 5` does it with the
fitter's seed 5; the project has 1. `./build.sh mister` makes `KonamiHornet.rbf`, the core on MiSTer's own framework, as the
betas up to 20261230 were. It fetches that framework, unmodified, from `Template_MiSTer` at a fixed commit.

The device is about 92 % full, and timing depends on the seed. `build.sh` does not check it: read
`output_files/HornetPF.sta.summary`. The release is seed 1: it meets every check at 100 and at -40 degrees C,
HDMI for a pixel clock of 165 MHz too, with the least setup to spare, 0.241 ns. Seed 2 missed that by 0.096 ns.

## Benches

`make -C sim` builds and runs the three that need no ROM data, with Verilator: `host_tb` (random command rings
through `arm_host`), `ddr3_tb` and `sdram_tb` (random traffic, every word read is checked).
`host_tb` needs MiSTer's framework too, which `build.sh sys` fetches.
The benches of the framework run from the repository's root: `sim/frame_tb/run.sh` (the picture's way to HDMI),
`sim/frame_tb/run.sh top` (the whole core with stand-ins for Intel's blocks), `sim/scan_tb/run.sh`, `sim/move_tb/run.sh`, and
`sim/yc_tb/run.sh`, which needs a checkout of Pinedra GPU.
