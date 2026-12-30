#!/usr/bin/env python3
"""mk_tb.py SRC OUT - Pinedra GPU's encoder bench (sim/own_yc/tb_own_yc.sv, SRC) for the encoder on this core's 64 MHz
clock: a pixel is 5 clocks at 15 kHz and 2 at 31 kHz, the increments, START and END are what main works out for
64 MHz (doc/FRAMEWORK_INTERFACE.md 19.2). Left out are the comparison with the path before the encoder and the one of
direct video with the analog pins: those files are Pinedra's, unchanged."""
import re
import sys

s = open(sys.argv[1], encoding='utf-8').read().replace('\r\n', '\n')


def r(a, b, n=1):
    global s
    assert s.count(a) == n, (s.count(a), a)
    s = s.replace(a, b)


i, j = s.index('    // as it was before the encoder\n'), s.index('    localparam int SYS_NTSC')
s = s[:i] + s[j:]
i, j = s.index('    // ================================================================ off: the pins as they were'), s.index("    // ================================================================ direct video with the encoder on")
s = s[:i] + s[j:]
r('PL = 2; HT', 'PL = 5; HT', 4)
r('PL = 1; HT', 'PL = 2; HT')
r('int   PL = 2,', 'int   PL = 5,')
r("        ce <= (PL == 2) ? ~ce : 1'b1;\n", "        pc <= pc + 1 >= PL ? 0 : pc + 1;\n        ce <= pc + 1 >= PL;\n")
r('    int   px = 0, ln = 0;\n', '    int   px = 0, ln = 0, pc = 0;\n')
r('if (PL == 2 &&', 'if (PL == 5 &&', 2)
for hx in set(re.findall(r"40'h([0-9A-F]{10})\b", s)):
    s = s.replace("40'h" + hx, "40'h%010X" % ((int(hx, 16) * 25 + 32) // 64))
r("b_first = 7'd25; b_last = 10'd87", "b_first = 7'd66; b_last = 10'd227", 2)
r("b_first = 7'd20; b_last = 10'd70", "b_first = 7'd53; b_last = 10'd183")
r('p * 160;', 'p * 400;')
r('j0 + 159;', 'j0 + 399;')
r('yy / 160.0;', 'yy / 400.0;')
r('0, 32, 2, 79}', '0, 32, 2, 199}', 2)
r('1, 32, 2, 83}', '1, 32, 2, 209}')
r('0, 1, 44}', '0, 1, 89}', 2)
i, j = s.index('    logic [26:0] ddl [8];'), s.index('    // ================================================================ ', s.index('    logic [26:0] ddl [8];'))
s = s[:i] + s[j:]
i, j = s.index('    // ---- 19.6, 4: off'), s.index("    // ---- 19.6's first paragraph")
s = s[:i] + s[j:]
i, j = s.index('    // ---- 19.6, 6: direct video'), s.index('    // ---- 19.6, 7 with k')
s = s[:i] + s[j:]
r('            t_off();\n', '')
r('            t_dv();\n', '')
open(sys.argv[2], 'w', encoding='utf-8', newline='\n').write(s)
