// SPDX-License-Identifier: GPL-3.0-or-later
//
// tb_move: framework/sync_move.sv on the board's three rasters (hornet_board.sv: 24 kHz, 15.7 kHz from the game, 15 kHz
// interlaced, whose frame's last line and its sync are 10 clocks longer: the moved ones differ by as much there). At each position: every line sync comes 10 clocks a step
// before the raster's own (after it where negative) and is as long; every field sync the lines before its own, by the
// same part of a line in both fields, as long as its own; the field's name at its end is the raster's; data enable is
// the raster's, less what the syncs and the time after them cover. At 0, 0 all goes through a clock later.
//     scripts: sim/move_tb/run.sh
`timescale 1ns/1ps
module tb_move;
logic clk = 0; always #5 clk = ~clk;
logic rst = 1;
logic [4:0] hpos = 0, vpos = 0;
logic i_hs = 0, i_vs = 0, i_f1 = 0, i_de = 0, o_hs, o_vs, o_f1, o_de;
sync_move dut (.*);

int mode = 0, x = 0, y = 0, fld = 0;
int lc, vt, hsb, vsb, x0, x1, y0, y1;
always_comb begin
    case (mode)
    0: begin lc = 2560; vt = 428; hsb = 600*4; vsb = 422; x0 = 41*4; x1 = 553*4; y0 = 27; y1 = 411; end
    1: begin lc = 4065; vt = 262; hsb = 773*5; vsb = 256; x0 = 60*5; x1 = 700*5; y0 = 14; y1 = 254; end
    default: begin lc = fld != 0 && y == 261 ? 4184 : 4174; vt = fld != 0 ? 262 : 263; hsb = 730*5; vsb = 254; x0 = 54*5; x1 = 694*5; y0 = 30; y1 = 222; end
    endcase
end
wire half = x >= 2087;
always_ff @(posedge clk) begin
    if (x + 1 >= lc) begin
        x <= 0;
        if (y + 1 >= vt) begin y <= 0; fld <= mode == 2 ? 1 - fld : 0; end else y <= y + 1;
        if (mode == 2 && y == 256) i_f1 <= fld == 0;
    end else x <= x + 1;
    if (mode != 2) i_f1 <= 0;
    i_hs <= x >= hsb;
    i_vs <= mode == 2 ? (y == 254 ? fld != 0 || half : y > 254 && (y != 262 || !half)) : y >= vsb;
    i_de <= x >= x0 && x < x1 && y >= y0 && y < y1;
end

longint now = 0;
longint ih [$], iv [$], oh [$], ov [$];
int iw [$], ow [$], ivl [$], ovl [$], if1 [$], of1 [$];
longint a, b, c, d;
logic hq = 0, vq = 0, ohq = 0, ovq = 0, de_q = 0;
int errors = 0, checks = 0, de_i = 0, de_o = 0, quiet = 0;
bit rec = 0;
task automatic err(input string s); errors++; if (errors < 20) $display("ERROR mode %0d, %0d %0d: %s", mode, $signed(hpos), $signed(vpos), s); endtask
always @(posedge clk) begin
    now++;
    hq <= i_hs; vq <= i_vs; ohq <= o_hs; ovq <= o_vs; de_q <= i_de;
    if (rec) begin
        if (i_hs && !hq) begin ih.push_back(now); a = now; end
        if (!i_hs && hq) iw.push_back(int'(now - a));
        if (o_hs && !ohq) begin oh.push_back(now); b = now; end
        if (!o_hs && ohq && b != 0) ow.push_back(int'(now - b));
        if (i_vs && !vq) begin iv.push_back(now); c = now; end
        if (!i_vs && vq && c != 0) begin ivl.push_back(int'(now - c)); if1.push_back(int'(i_f1)); end
        if (o_vs && !ovq) begin ov.push_back(now); d = now; end
        if (!o_vs && ovq && d != 0) begin ovl.push_back(int'(now - d)); of1.push_back(int'(o_f1)); end
        de_i += int'(i_de); de_o += int'(o_de);
        if (o_de && !(de_q || i_de)) err("data enable outside the picture");
        if (o_de && (o_hs || o_vs)) err("data enable in a sync");
    end
end

task automatic one(input int m, input int hp, input int vp);
    longint t, best, k, s0, sh; int n; real ln;
    rec = 0; mode = m; hpos = 5'(hp); vpos = 5'(vp);
    repeat (6 * 1_100_000) @(posedge clk);            // six fields: the lengths are known
    ih.delete(); iv.delete(); oh.delete(); ov.delete(); iw.delete(); ow.delete(); ivl.delete(); ovl.delete(); if1.delete(); of1.delete();
    a = 0; b = 0; c = 0; d = 0; de_i = 0; de_o = 0;
    wait (y == 100 && x == 0); rec = 1;
    repeat (5 * 1_100_000) @(posedge clk);
    rec = 0;
    ln = m == 0 ? 2560 : m == 1 ? 4065 : 4174;
    // lines
    foreach (oh[i]) if (i > 1 && i < oh.size() - 2) begin
        best = 1 << 30;
        foreach (ih[j]) begin t = oh[i] - (ih[j] - hp * 10); if (t < 0) t = -t; if (t < best) best = t; end
        if (best > (m == 2 ? 13 : 3)) err($sformatf("a line sync %0d clocks off", best));
        if (i > 1 && i < oh.size() - 2) begin t = oh[i+1] - oh[i]; if (t < longint'(ln) - (m == 2 ? 10 : 1) || t > longint'(ln) + (m == 2 ? 20 : 1)) err($sformatf("a line of %0d", t)); end
    end
    foreach (ow[i]) if (i > 1 && ow[i] != iw[2] && !(m == 2 && (ow[i] - iw[2] == 10 || iw[2] - ow[i] == 10))) err($sformatf("a line sync %0d clocks long, not %0d", ow[i], iw[2]));
    // fields
    n = ov.size(); if (n < 3) err("field syncs missing");
    s0 = -1;
    foreach (ov[i]) begin
        best = 1 << 30;
        foreach (iv[j]) begin t = ov[i] - (iv[j] - longint'(vp * ln)); if ((t < 0 ? -t : t) < (best < 0 ? -best : best)) best = t; end
        if (iv.size() != 0 && (best < -200 || best > longint'(ln / 2) + 200)) begin if (i > 0 && i < n - 1) err($sformatf("a field sync %0d clocks off", best)); end
        else begin if (s0 >= 0 && (best - s0 > 14 || s0 - best > 14)) err($sformatf("the fields' syncs differ: %0d, %0d", best, s0)); s0 = best; end
    end
    foreach (ovl[i]) if (ovl[i] < ivl[0] - 14 || ovl[i] > ivl[0] + 14) err($sformatf("a field sync %0d long, not %0d", ovl[i], ivl[0]));
    if (m == 2) foreach (of1[i]) if (i > 0 && of1[i] == of1[i-1]) err("the field's name does not change");
    // the name: that of the raster's sync nearest to it
    if (m == 2 && of1.size() > 1 && if1.size() > 1) begin
        int j0; best = 1 << 30; j0 = 0;
        foreach (iv[j]) begin t = ov[1] - (iv[j] - longint'(vp * ln)); if (t < 0) t = -t; if (t < best) begin best = t; j0 = j; end end
        if (j0 < if1.size() && if1[j0] != of1[1]) err("the field's name is the other's");
    end
    if (hp == 0 && vp == 0 && de_i - de_o > 4) err("the picture is cut at 0, 0");
    if (de_o * 100 < de_i * 85) err($sformatf("only %0d of %0d of the picture", de_o, de_i));
    checks++;
    $display("mode %0d, position %0d %0d: %0d lines, %0d fields, picture %0d %%", m, hp, vp, oh.size(), n, longint'(de_o) * 100 / de_i);
endtask

initial begin
    int m;
    if (!$value$plusargs("mode=%d", m)) m = 0;
    repeat (4) @(posedge clk); rst = 0;
    one(m, 0, 0); one(m, 15, 0); one(m, -16, 0); one(m, 0, 15); one(m, 0, -16); one(m, 15, 15); one(m, -16, -16); one(m, 3, -5); one(m, -1, 1);
    $display("tb_move mode %0d: %s, %0d errors", m, errors == 0 ? "PASS" : "FAIL", errors);
    $finish;
end
endmodule
