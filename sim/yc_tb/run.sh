#!/bin/bash
# sim/yc_tb: Pinedra's encoder bench at 64 MHz. PF: a checkout of Pinedra GPU (MSYS2 MinGW64 shell, from the repository's root)
set -e
O=obj_verilator/yc_tb; mkdir -p $O
python3 sim/yc_tb/mk_tb.py ${PF:?}/sim/own_yc/tb_own_yc.sv $O/tb.sv
python3 $PF/fpga/own/mk_yc_sin.py $O/yc_sin.hex
verilator --binary --timing -O3 -CFLAGS -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN --top-module tb_own_yc -Mdir $O \
    framework/yc_enc.sv framework/dv_out.sv framework/analog_out.sv framework/sync_comp.sv $O/tb.sv > $O/build.log 2>&1 || { grep -E '%Error|error:' $O/build.log | head; exit 1; }
cd $O; ./Vtb_own_yc | grep -v '^- '
