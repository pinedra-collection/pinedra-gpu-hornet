#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# The bench tb_frame.sv: run.sh builds it and runs every case beside the others; run.sh PLUSARGS runs that one;
# run.sh top the whole top level, tb_top.sv.
# Needs verilator and g++ on PATH (MSYS2: MSYSTEM=MINGW64 bash -lc).
set -e
cd "$(dirname "$0")/../.."
if [ "$1" = top ]; then
    # the encoder's sine for $readmemh, from the file Quartus reads
    sed -n 's/^[0-9a-f]* : \(.*\);/\1/p' framework/ip/yc_sin.mif > yc_sin.hex
    O=obj_verilator/top_tb; mkdir -p $O; [ -f build_id.v ] || echo '`define BUILD_DATE "000000"' > build_id.v
    F="$(grep SYSTEMVERILOG framework/files.qip | sed 's/.* //') sim/frame_tb/stubs.sv sim/frame_tb/tb_top.sv"
    verilator --binary --timing -O3 -fno-dfg -j 6 -CFLAGS -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN -Wno-TIMESCALEMOD -Irtl/cpu/sharc2 -Irtl/raster -I. \
        --top-module tb_top -Mdir $O $F > $O/build.log 2>&1 || { grep -E '%Error|error' $O/build.log; exit 1; }
    shift; for p in ${PARTS:-0 1 2 3 4 5 6 7}; do $O/Vtb_top +part=$p "$@" > $O/part$p.log 2>&1 & done; wait; grep -hv '^- V' $O/part?.log | cut -c1-900; exit
fi
O=obj_verilator/frame_tb; mkdir -p $O
F="framework/dc_ram.sv framework/mem_guard.sv framework/vid_geom.sv framework/vid_fetch.sv framework/vid_scale.sv framework/vid_meter.sv framework/scanout.sv framework/scan_port.sv rtl/mister/pic_writer.sv sim/frame_tb/tb_frame.sv"
verilator --binary --timing -O3 -j 4 -CFLAGS -O2 -Wno-fatal -Wno-lint -Wno-TIMESCALEMOD -Wno-MULTIDRIVEN -Wno-BLKSEQ --top-module tb_frame -Mdir $O $F > $O/build.log 2>&1 || { grep -E '%Error|error' $O/build.log; exit 1; }
if [ $# -gt 0 ]; then exec $O/Vtb_frame "$@"; fi
for a in "+case=0" "+case=1" "+case=2" "+case=3" "+case=0 +cut +frames=48" "+case=1 +cut +frames=48" \
    "+case=1 +calm +frames=30" "+case=2 +calm +frames=30"; do $O/Vtb_frame $a +frames=9 2>&1 | grep -v "^- " & done
for a in "+case=1 +fault=1 +frames=5" "+case=0 +fault=2 +frames=5"; do $O/Vtb_frame $a 2>&1 | grep "^case" | sed 's/$/ (must fail)/' & done
wait
