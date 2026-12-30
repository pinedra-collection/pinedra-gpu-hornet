#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# build.sh [SEED] - the core with Quartus Prime Lite 17.0.2, on Pinedra's framework (framework/): output_files/HornetPF.rbf.
# build.sh mister [SEED] - the one on MiSTer's framework: output_files/KonamiHornet.rbf. That framework (sys/) is taken
# unmodified from Template_MiSTer at the commit below.
# build.sh sys - that framework alone.
set -eu
cd "$(dirname "$0")"
REV=HornetPF
if [ "${1:-}" = mister ]; then REV=KonamiHornet; shift; elif [ "${1:-}" != sys ]; then
    [ $# -eq 0 ] || sed -i "s/^\(set_global_assignment -name SEED\) .*/\1 $1/" HornetPF.qsf
    exec quartus_sh --flow compile HornetPF
fi
SYS=d6324f239f43d3b357ddcd82326e10533e32af6e
if [ ! -d sys ]; then
    t=$(mktemp -d)
    git -C "$t" init -q
    git -C "$t" fetch -q --depth 1 https://github.com/MiSTer-devel/Template_MiSTer.git "$SYS"
    git -C "$t" archive FETCH_HEAD sys | tar -x
    rm -rf "$t"
fi
[ "${1:-}" != sys ] || exit 0
[ $# -eq 0 ] || sed -i "s/^\(set_global_assignment -name SEED\) .*/\1 $1/" KonamiHornet.qsf
quartus_sh --flow compile $REV
