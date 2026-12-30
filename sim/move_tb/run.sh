#!/bin/bash
# sim/move_tb: builds and runs the bench of the moved syncs (MSYS2 MinGW64 shell, from the repository's root)
set -e
O=obj_verilator/move_tb; mkdir -p $O
verilator --binary --timing -O3 -CFLAGS -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-PROCASSINIT --top-module tb_move -Mdir $O \
    framework/sync_move.sv sim/move_tb/tb_move.sv > $O/build.log 2>&1 || { grep -E '%Error|error:' $O/build.log | head; exit 1; }
for m in 0 1 2; do $O/Vtb_move +mode=$m > $O/$m.log 2>&1 & done; wait
grep -hv '^- ' $O/[012].log
