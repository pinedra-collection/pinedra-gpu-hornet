#!/bin/bash
# sim/scan_tb: builds and runs the scanout's bench (MSYS2 MinGW64 shell, from the repository's root)
set -e
O=obj_verilator/scan_tb
mkdir -p $O
verilator --binary --timing -O3 -CFLAGS -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-PROCASSINIT --top-module tb_scan -Mdir $O \
    framework/scanout.sv framework/scan_port.sv framework/dc_ram.sv rtl/mister/pic_writer.sv sim/scan_tb/tb_scan.sv > $O/build.log 2>&1 \
    || { grep -E '%Error|error:' $O/build.log | head; exit 1; }
cd $O && python3 ../../sim/scan_tb/run.py . "$@"
