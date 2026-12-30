// SPDX-License-Identifier: GPL-3.0-or-later
//
// The whole top level with the board in it and stand-ins for Intel's blocks (stubs.sv): its wiring. The bench is MiSTer's
// main program at the HPS's word and the ARM at the control block in port 1's memory.
//
//   start    the identity word, the menu text whole, the board in reset until main has started
//   ARM      the core's words in the control block, a session, a program's own menu lines, hidden lines
//   input    a key, the mouse, both pads and their sticks as entries of the input ring; the option word
//   picture  a known picture in place of the board's (its raster is the board's): on HDMI every pixel in its place,
//            at 4:3 and full screen; what main is told of the picture's size; main's reset and what comes after it
//
//   analog   the raster at the VGA pins and every pixel of it in each of the scanout's modes, HDMI beside it; the game's own
//            raster and its position; the visible area; a program's refresh; direct video; the colour encoder
//   waiting  HDMI's frames as long as the game's while a program asks for it, and not else
//
//     sim/frame_tb/run.sh top          +part  0 start, ARM and input, 1 the picture, 2 main's reset under it, 3 and 4 the
//                                      analog picture, 5 waiting, direct video, the encoder

`timescale 1ns/1ps
module tb_top;
logic c1 = 0, c2 = 0, c3 = 0;
always #10 c1 = ~c1;
always #10.1 c2 = ~c2;
always #9.9 c3 = ~c3;
wire hdmi_clk, hdmi_de, hdmi_hs, hdmi_vs; wire [23:0] hdmi_d;
wire [15:0] sdram_dq; wire scl, sda, iscl, isda, cd;
pullup (scl); pullup (sda); pullup (iscl); pullup (isda); pullup (cd);
wire sd_clk, sd_cke, vhs, vvs;
wire [5:0] vr, vg, vb;
hornet_top #(.START(3000)) dut (.clk1_50(c1), .clk2_50(c2), .clk3_50(c3), .hdmi_clk, .hdmi_de, .hdmi_hs, .hdmi_vs, .hdmi_d, .hdmi_int(1'b1),
    .hdmi_scl(scl), .hdmi_sda(sda), .io_en_n(1'b0), .vga_r(vr), .vga_g(vg), .vga_b(vb), .vga_hs(vhs), .vga_vs(vvs), .btn_user_n(1'b1), .btn_osd_n(1'b1), .btn_reset_n(1'b1), .alt_miso(1'b1),
    .alt_cd_spdif(cd), .io_scl(iscl), .io_sda(isda), .adc_sdo(1'b0), .sw_lo(2'b00), .key_n(2'b11), .sw(2'b00), .sdram_dq, .sdram_clk(sd_clk),
    .sdram_cke(sd_cke));

int errors = 0;
task automatic err(input string s); errors++; if (errors < 25) $display("ERROR %0t: %s", $time, s); endtask

// ---- main ----
logic [15:0] a;
logic [2:0]  ss = 0;
task automatic out(input logic [31:0] v); #37; dut.u_hps.fpga_interfaces.gp = v; endtask
task automatic x(input logic [15:0] w);
    int n = 0;
    out({2'b10, 9'd0, ss, 2'b00, w}); out({2'b10, 9'd0, ss, 2'b10, w});
    while (!dut.gp_in[17] && n < 5000) begin #20; n++; end
    if (n >= 5000) err("no acknowledge");
    a = dut.gp_in[15:0];
    out({2'b10, 9'd0, ss, 2'b00, w});
    n = 0; while (dut.gp_in[17] && n < 5000) begin #20; n++; end
endtask
task automatic sel(input logic [2:0] s); ss = s; out({2'b10, 9'd0, s, 18'd0}); #100; endtask
task automatic cmd(input logic [15:0] w[]); sel(3'b100); foreach (w[i]) x(w[i]); sel(3'b000); endtask

// ---- the ARM ----
localparam longint unsigned CT = 'h3100_0000 >> 3;
`define M dut.u_hps.fpga_interfaces.mem1
function automatic logic [63:0] rd(input longint unsigned o); return `M.exists(CT + (o >> 3)) ? `M[CT + (o >> 3)] : 64'hDEAD; endfunction
int ev = 0;
task automatic event_is(input logic [3:0] ty, input logic [31:0] v, input string what);
    logic [63:0] e;
    #20000;
    if (rd('h2000) != longint'(ev + 1)) err($sformatf("%s: %0d events counted, not %0d", what, rd('h2000), ev + 1));
    e = rd('h2800 + 8 * (ev % 256));
    if (e != {16'(ev), ty, 12'd0, v}) err($sformatf("%s: entry %016x, not type %0d %08x", what, e, ty, v));
    ev = int'(rd('h2000));
endtask

// ---- the picture: a colour for each place ----
int  vx = 0, vy = 0; logic de_q = 0;
function automatic logic [23:0] col(input int px, input int py); return {8'(px), 8'(py), 6'(px * 7 + py * 3), px[8], py[8]}; endfunction
// the source's pixel for one on HDMI: the scaler's steps are 20-bit fractions, rounded down
function automatic logic [23:0] want(input longint x, y);
    return col(int'(((2 * x + 1) * longint'((512 << 20) / pw)) >> 21), int'(((2 * y + 1) * longint'((384 << 20) / ph)) >> 21));
endfunction
bit  frc = 0, dbg = 0;
initial dbg = $test$plusargs("dbg") != 0;
always @(negedge dut.clk) if (dut.vid_ce && !dut.board_reset) begin
    if (dut.vid_de) vx++;
    if (!dut.vid_de && de_q) begin vx = 0; vy++; end
    if (dut.vid_vs) vy = 0;
    de_q = dut.vid_de;
end else if (dut.board_reset) begin vx = 0; vy = 0; de_q = 0; end
logic [23:0] nxt;
always @(posedge dut.clk) if (frc) begin
    #1 nxt = col(vx, vy);
    force dut.vid_r = nxt[23:16]; force dut.vid_g = nxt[15:8]; force dut.vid_b = nxt[7:0];
end

int  hx = 0, hy = 0, wrong = 0, lit = 0, frames = 0, f_wrong = 0, f_lit = 0, f_lines = 0, x0 = 160, pw = 960, y0 = 0, ph = 720;
logic hde = 0, hvs = 0;
always @(negedge hdmi_clk) begin
    if (dbg && hdmi_de && hy == 100 && hx % 97 == 0 && frames % 4 == 0) $display("dbg: %0d,%0d %h, want %h", hx, hy, hdmi_d, want(hx - x0, hy - y0));
    if (hdmi_de) begin
        if (hx >= x0 && hx < x0 + pw && hy >= y0 && hy < y0 + ph) begin
            lit++;
            if (hdmi_d != want(hx - x0, hy - y0)) wrong++;
        end else if (hdmi_d != 0) wrong++;
        hx++;
    end
    if (!hdmi_de && hde) begin hx = 0; hy++; end
    if (hdmi_vs && !hvs) begin f_wrong = wrong; f_lit = lit; f_lines = hy; wrong = 0; lit = 0; hy = 0; frames++; end
    hde = hdmi_de; hvs = hdmi_vs;
end
task automatic picture(input string what);
    @(posedge hdmi_vs); #1000;
    $display("  %s: %0d lines, %0d pixels, %0d wrong", what, f_lines, f_lit, f_wrong);
    if (dbg) for (int y = 0; y < 3; y++) $display("dbg: buffer 0 row %0d %h %h; bursts %0d; f_base %h fb_base %h", y, dut.u_hps.fpga_interfaces.mem0[128 * (y + 1)], dut.u_hps.fpga_interfaces.mem0[128 * (y + 1) + 1], dut.u_hps.fpga_interfaces.n_wr0, dut.f_base, dut.fb_base);
    if (f_lines != 720 || f_lit != pw * ph || f_wrong != 0) err({what, ": HDMI's picture"});
endtask

// the pictures written to each buffer, and none into one that is shown
int nb [4]; logic jt_q = 0;
always @(posedge dut.clk) begin
    jt_q <= dut.u_pic.j_t;
    if (jt_q != dut.u_pic.j_t && !dut.sys_reset) begin
        if (dut.u_pic.j_hdr) nb[dut.u_pic.j_buf]++;
        if (dut.shown && dut.u_pic.j_buf == dut.f_base[22:21]) err("a line into the buffer HDMI shows");
        if (dut.sc_run && dut.a_have && dut.u_pic.j_buf == dut.a_buf) err("a line into the buffer the scanout shows");
    end
end

string t, own = "T,Hello;"; int k, n0, part = 0;
longint n_wr;
initial begin
    void'($value$plusargs("part=%d", part));
    #1000 if (dut.gp_in !== 32'h5CA623A4) err($sformatf("identity word %08x", dut.gp_in));
    #100000 if (!dut.board_reset) err("the board runs before main has started");
    out(0); #300 out(32'h8000_0000); #60000;
    if (rd('h10) != {16'd0, 16'd1, 32'h544E_4850} || rd('h38) != 64'hFFFF_FFFF_0000_0000 || rd('h8010) != {32'd63, 32'd0}) err("the control block at the start");
    if (dut.board_reset) err("the board stays in reset");
    case (part) 0: menu_and_input(); 3, 4: analog(); 5: waiting(); 6: lates(); 7: monitor_type(); default: the_picture(); endcase
    $display("  pictures in each buffer: %0d %0d %0d %0d", nb[0], nb[1], nb[2], nb[3]);
    if (part != 0 && nb[0] * 4 < nb[0] + nb[1] + nb[2] + nb[3]) err("the first buffer, MiSTer's screenshot, has few of the pictures");
    if (dut.u_hps.fpga_interfaces.n_bad0 != 0) err("writes outside the picture's memory");
    $display("top, part %0d: %0d errors at %0t: %s", part, errors, $time, errors == 0 ? "PASS" : "FAIL");
    $finish;
end
task automatic menu_and_input();
    // the menu text
    sel(3'b100); x(16'h0014); t = "";
    for (k = 0; k < 1024; k++) begin x(0); if (a[7:0] == 0) break; t = {t, string'(a[7:0])}; end
    sel(0);
    $display("  the menu text: %0d characters: %s", t.len(), t);
    if (t.len() < 300 || t.len() > 1023 || t.substr(0, 15) != "KonamiHornet;;-;" || t.substr(95, 104) != ";P1,Video;" || t.substr(t.len() - 9, t.len() - 7) != "V,v") err("the menu text");
    // a session, the program's own lines, two menu lines hidden
    `M[CT + 'h20/8] = {32'd1024, 32'h3180_0000};
    for (k = 0; k < 928; k++) `M[CT + 'h3000/8 + longint'(k)] = k < 8 ? 64'(own[k]) : 64'd0;
    `M[CT + 'h60/8] = {32'h4544_4948, 8'd0, 8'd1, 16'h0003};
    `M[CT + 'h30/8] = {32'd0, 32'h0010_0000};
    #2_000_000;
    if (dbg) $display("dbg: m %0d, restart %b, sys %b brd %b, epoch %h p_epoch %h, reads %0d writes %0d, ddr idle %b", dut.host.m, dut.restart, dut.sys_reset, dut.board_reset, dut.host.epoch, dut.host.p_epoch, dut.u_hps.fpga_interfaces.n_rd1, dut.u_hps.fpga_interfaces.n_wr1, dut.ddr_idle);
    if (rd('h38) >> 32 != 1) err($sformatf("the epoch is not acknowledged: %016x", rd('h38)));
    cmd('{16'h002E, 16'h0000}); if (a != 16'h0003) err($sformatf("the hidden lines %04x", a));
    sel(3'b100); x(16'h0014); t = ""; for (k = 0; k < 1024; k++) begin x(0); if (a[7:0] == 0) break; t = {t, string'(a[7:0])}; end sel(0);
    if (t.len() != 104 || t.substr(96, 103) != "T,Hello;") err({"the program's lines: ", t});
    // input
    ev = 0;
    cmd('{16'h0005, 16'h001C});                             event_is(1, 32'h21C, "a key down");
    cmd('{16'h0005, 16'h00F0, 16'h001C});                   event_is(1, 32'h01C, "a key up");
    cmd('{16'h0004, 16'h0309, 16'h0011, 16'h0022});         event_is(2, 32'h03221109, "the mouse");
    cmd('{16'h0002, 16'h0810, 16'h0000});                   event_is(3, 32'h810, "pad 1");
    cmd('{16'h001A, 16'h0000, 16'h7F81});                   event_is(4, 32'h7F81, "pad 1's stick");
    cmd('{16'h0003, 16'h0420, 16'h0000});                   event_is(5, 32'h420, "pad 2");
    cmd('{16'h001A, 16'h0001, 16'h8040});                   event_is(6, 32'h8040, "pad 2's stick");
    cmd('{16'h003D, 16'h0001, 16'h1122});                   event_is(6, 32'h11122, "pad 2's right stick");
    cmd('{16'h0010, 16'h0001, 16'h0000});                   event_is(7, 32'h1, "pad 3");
    cmd('{16'h001A, 16'h0002, 16'h0102});                   event_is(8, 32'h0102, "pad 3's stick");
    cmd('{16'h0013, 16'h0080, 16'h0000});                   event_is(13, 32'h80, "pad 6");
    cmd('{16'h003D, 16'h0005, 16'h0304});                   event_is(14, 32'h10304, "pad 6's right stick");
    cmd('{16'h001E, 16'h0000, 16'h4000, 16'h0001, 0, 0, 0, 0, 0}); #20000;
    if (rd('h2010) != 64'h1_4000_0000) err($sformatf("the option word %016x", rd('h2010)));
endtask
// ---- the analog picture: the pins' syncs, and every pixel before the overlay ----
longint ck = 0, lat_h = 0, lat_v = 0, vper = 0, per_lo = 0, per_hi = 0;
int  ln_c = 0, ln_n = 0, ln_p = 0, ax = 0, ay = 0, a_bad = 0, a_lit = 0, af_bad = 0, af_lit = 0, avis = 0, a_v = 480, a_i = 0;
logic ph_q = 1, pv_q = 1, ade_q = 0, avs_q = 0;
always @(negedge dut.clk) begin
    ck++;
    if (!vhs && ph_q) begin
        if (ck - lat_h < per_lo) per_lo = ck - lat_h;
        if (ck - lat_h > per_hi) per_hi = ck - lat_h;
        lat_h = ck; ln_c++;
    end
    if (!vvs && pv_q) begin vper = ck - lat_v; lat_v = ck; ln_p = ln_n; ln_n = ln_c; ln_c = 0; end
    ph_q = vhs; pv_q = vvs;
    if (dut.v_ce) begin
        if (dut.v_de) begin
            automatic int mx = avis * 32 / 10, my = a_v * avis / 200, aw, ah, y;
            aw = 640 - 2 * mx; ah = (a_v - 2 * my) * (a_i != 0 ? 2 : 1); y = (ay - my) * (a_i != 0 ? 2 : 1) + (a_i != 0 ? int'(dut.v_f1) : 0);
            a_lit++;
            if (dut.v_rgb != (ax >= mx && ax < mx + aw && y >= 0 && y < ah ? col((ax - mx) * 512 / aw, y * 384 / ah) : 24'd0)) begin
                a_bad++;
                if (dbg && a_bad < 5) $display("dbg: analog %0d,%0d %h", ax, ay, dut.v_rgb);
            end
            ax++;
        end else if (ade_q) begin ax = 0; ay++; end
        if (dut.v_vs && !avs_q) begin af_bad = a_bad; af_lit = a_lit; a_bad = 0; a_lit = 0; ay = 0; ax = 0; end
        ade_q = dut.v_de; avs_q = dut.v_vs;
    end
end
// clocks a line, lines in two fields, the picture's lines in one (0: the game's raster, its pixels not looked at)
task automatic raster(input string what, input int lc, input int two, input int act, input int il);
    a_v = act; a_i = il;
    repeat (2) @(negedge vvs);
    per_lo = 1 << 30; per_hi = 0; repeat (3) @(negedge vvs); #1000;
    $display("  %s: lines of %0d to %0d clocks, %0d + %0d lines, %0d pixels, %s", what, per_lo, per_hi, ln_p, ln_n, af_lit, act == 0 ? "their colours not checked" : $sformatf("%0d wrong", af_bad));
    if (per_lo < lc - (act == 0 ? 10 : 0) || per_hi > lc + (act == 0 ? 20 : 0) || ln_p + ln_n != two) err({what, ": the raster"});
    if (act != 0 && (af_lit != 640 * act || af_bad != 0)) err({what, ": the picture"});
endtask
task automatic opts(input logic [31:0] v); cmd('{16'h001E, v[15:0], v[31:16], 0, 0, 0, 0, 0, 0}); endtask
// a new session: the board starts again
int ses = 1;
task automatic again();
    ses++; `M[CT + 'h30/8] = {32'd0, 12'(ses), 20'd0}; #400_000;
    if (!dut.in_sess) err("no session");
    repeat (4) @(posedge dut.vid_vs);
endtask
// the epoch is acknowledged with bit 25 in memory as the raster has it
always @(posedge dut.in_sess) begin
    wait (dut.host.session || !dut.in_sess);
    if (dut.host.session && dut.host.mon_put != dut.mon24) err("a session with an old Monitor Type at 0x2010");
end
task automatic start_picture();
    opts(32'h0200_0000);                                             // Monitor Type 24 kHz
    frc = 1;
    cmd('{16'h0020, 1280, 16, 32, 48, 720, 4, 5, 20, 16'h0004, 16'h0404, 16'h0000});
    cmd('{16'h0001, 16'h0000});
    `M[CT + 'h20/8] = {32'd1024, 32'h3180_0000};
    `M[CT + 'h30/8] = {32'd0, 32'h0010_0000};
    #300_000;
    wait (dut.run);
    wait (dut.shown); repeat (2) @(posedge hdmi_vs);
endtask
task automatic monitor_type();
    start_picture();
    // Monitor Type at 15 kHz: at 31 kHz the raster and the game have 24 kHz all the same
    opts(32'h0000_0000); again();
    if (!dut.board.opt15 || (rd('h2010) >> 25 & 1) != 0 || dut.sc_run) err("Auto: not the 15 kHz picture");
    opts(32'h0000_0002); #5_000_000;
    if (!dut.board.opt15 || (rd('h2010) >> 25 & 1) != 0 || !dut.sc_run) err("Monitor Type changes in a session");
    again();
    if (dut.board.opt15 || (rd('h2010) >> 25 & 1) == 0) err("31 kHz with Monitor Type at 15 kHz: not the 24 kHz picture");
    raster("480p, Monitor Type 15 kHz", 2033, 1050, 480, 0);
    picture("HDMI beside it");
    // back to Auto in the session: what a 15 kHz monitor gets is not the raw 24 kHz raster
    opts(32'h0000_0000); #1_000_000;
    if (dut.board.opt15 || !dut.sc_run || dut.vid_31k) err("31 kHz to Auto in a session: the raw raster at 24 kHz on the analog output");
    opts(32'h0000_0004); again();
    if (!dut.board.opt15 || (rd('h2010) >> 25 & 1) != 0) err("Analog video at 15 kHz: not the 15 kHz picture");
    // Pinedra Collection's value for 31 kHz, written together with the session's start
    opts(32'h0000_0000); #1_000_000;
    `M[CT + 'h68/8] = {32'h444C_4F48, 32'h0006_0002}; again();
    if (dut.board.opt15 || (rd('h2010) >> 25 & 1) == 0) err("31 kHz held by 0x68: not the 24 kHz picture");
    `M[CT + 'h68/8] = 0;
endtask
task automatic analog();
    longint d;
    start_picture();
    if (part == 3) begin
    raster("the game's 24 kHz", 2560, 856, 0, 0);
    `M[CT + 'h48/8] = {32'h534F_5041, 32'h0000_0005}; #100_000;        // the position: 5 steps right
    @(posedge dut.vid_hs); d = ck; @(posedge dut.v_hs);
    if (2560 - (ck - d) < 45 || 2560 - (ck - d) > 50) err($sformatf("the position moves the line sync by %0d clocks", 2560 - (ck - d)));
    `M[CT + 'h48/8] = 0;
    opts(32'h0200_0002);                                             // 31 kHz
    raster("480p", 2033, 1050, 480, 0);
    picture("HDMI beside it");
    cmd('{16'h0023, 0, 0}); if (a != 640) err($sformatf("main is told of a width of %0d", a));
    opts(32'h0200_0000 | 32'h2 | 32'd7 << 20); avis = 7;
    raster("480p, visible area 93 %", 2033, 1050, 480, 0);
    `M[CT + 'h8018/8] = 64'h8300; #100_000; avis = 3;                    // the program's word
    raster("480p, 97 % by 0x8018", 2033, 1050, 480, 0);
    if (dut.board.border) err("the white border without its option");
    cmd('{16'h001E, 0, 0, 0, 0, 16'h2000, 0, 0, 0}); #100_000; if (!dut.board.border) err("the white border by option bit 77");
    opts(0); #100_000; if (dut.board.border) err("the white border off again");
    `M[CT + 'h8018/8] = 0; #100_000;
    opts(32'h0200_0002); avis = 0;
    `M[CT + 'h70/8] = 64'h0000_0000_0000_FA05; `M[CT + 'h78/8] = {32'h4E41_4353, 32'd0}; #100_000;   // 5 pixels more, 3 lines less
    raster("480p, a program's refresh", 2045, 1044, 480, 0);
    end else begin
    opts(32'h0200_0004);                                             // 15 kHz, from the 24 kHz raster's picture
    raster("480i", 4065, 525, 240, 1);
    opts(32'h0200_0014);
    raster("240p", 4076, 524, 240, 0);
    opts(32'h0200_0024);
    raster("576i", 4096, 625, 288, 1);
    opts(32'h0200_0000); #100_000;
    raster("the game's 24 kHz", 2560, 856, 0, 0);
    opts(32'h0000_0000); again();
    raster("the game's picture at 15 kHz", 4174, 525, 0, 0);
    end
    if (dut.st_under != 0) err($sformatf("%0d underruns", dut.st_under));
endtask
real hv [4];
task automatic hdmi_frame(input string what, input bit waits);
    real t0, p; repeat (2) @(posedge hdmi_vs); t0 = $realtime; repeat (3) @(posedge hdmi_vs); p = ($realtime - t0) / 3.0e6;
    $display("  %s: HDMI's frames %0.3f ms, 0x2008 %h", what, p, rd('h2008));
    // (the game's: 428 lines of 2,560 clocks of 64 MHz)
    if ((p > 17.02 && p < 17.22) != waits) err({what, ": HDMI's frames"});
endtask
int dvx = 0, dvy = 0, dv_bad = 0, dv_n = 0; logic dvq = 0; bit dvc = 0;
always @(negedge hdmi_clk) if (dvc) begin
    if (hdmi_de) begin
        if (hdmi_d != 0) dv_n++;
        // (its data enable begins 4 pixels into the raster's second line; the picture is at 41, 27)
        if (hdmi_d != (dvx / 4 >= 37 && dvx / 4 < 549 && dvy >= 26 && dvy < 410 ? col(dvx / 4 - 37, dvy - 26) : 24'd0)) begin dv_bad++; if (dbg && dv_bad < 9) $display("dbg: dv %0d,%0d %h", dvx, dvy, hdmi_d); end
        dvx++;
    end else if (dvq) begin dvx = 0; dvy++; end
    dvq = hdmi_de;
end
task automatic waiting();
    int n, m;
    start_picture();
    if (rd('h2008) >> 16 & 7 != 2) err("0x2008 does not say that HDMI can wait");
    hdmi_frame("not asked", 0);
    `M[CT + 'h50/8] = {32'h5449_4157, 32'd2_500_000}; #100_000;
    hdmi_frame("waiting", 1);
    if ((rd('h2008) >> 16 & 7) != 6) err("0x2008 does not say that HDMI waits");
    picture("while waiting");
    opts(32'h0200_0040); #100_000; hdmi_frame("VSync follows the analog video", 0);
    opts(32'h0200_0000); `M[CT + 'h50/8] = 0; #100_000; hdmi_frame("no more", 0);
    // direct video: the game's raster at the HDMI pins
    cmd('{16'h0001, 16'h0400}); @(posedge dut.v_vs); @(posedge dut.v_vs); #100_000;
    dvx = 0; dvy = 0; dvq = 0; dvc = 1; @(posedge dut.v_vs); dvc = 0;
    $display("  direct video: %0d clocks of the picture, %0d wrong", dv_n, dv_bad);
    if (dv_n < 511 * 4 * 384 || dv_bad != 0) err("direct video");
    // the encoder: S-Video, NTSC as main works it out for 64 MHz
    cmd('{16'h0001, 16'h0000}); cmd('{16'h0041, 16'h0001, 16'h5000, 16'h5181, 16'h000E, 16'h08E3, 16'h0001, 16'h0000});
    #100_000; @(negedge dut.v_de); #4000; n = 0; m = 0;
    repeat (200_000) begin @(negedge dut.clk); if (vb != 0) n++; if (vr != 32) m++; end
    $display("  the encoder: on %b, burst %0d to %0d, blue %0d, colour signal away from the middle in %0d of 200000 clocks", dut.y_enc, dut.yc_bst[16:10], dut.yc_bst[9:0], n, m);
    if (!dut.y_enc || n != 0 || m < 20_000 || dut.yc_bst != {7'd66, 10'd227}) err("the encoder");
    cmd('{16'h0041, 16'h0000}); #100_000; if (dut.y_enc) err("the encoder stays on");
endtask
// ---- the counts of lines that were not there (0x8020 to 0x8037): each fault made once, the others' counts must stand ----
// The tile layer's lines are also counted here from the pixels written into each bank.
`define V dut.board.video
int  kn [4], kl [4], k_ref = 0, k_last = 0, lines = 0; bit k_on = 0;
int beat0 = 0; logic [2:0] kf_q = 0;
always @(negedge dut.clk) begin
    if (`V.line_start && `V.vf == 6 && `V.s_rvalid) beat0++;
    if (`V.kf == 1 && kf_q == 0) begin kn[`V.b_bank] = 0; kl[`V.b_bank] = int'(`V.b_line); end
    kf_q = `V.kf;
    if (`V.kb_we) kn[`V.kb_wa[11:10]]++;
    // (this is the second half of the line's first clock: what is written at its end is late)
    if (`V.line_start && `V.vpos_vis) begin
        lines++;
        if (k_on && !(kl[`V.vpos[1:0]] == int'(`V.vpos) && kn[`V.vpos[1:0]] >= 511)) begin k_ref++; k_last = int'(`V.vpos); end
        kn[`V.vpos[1:0]] = 0;
    end
end
int c_was [6];
function automatic int cnt(input int i); logic [63:0] v; v = rd(i < 4 ? 'h8020 : 'h8028); return int'(v[16 * (i % 4) +: 16]); endfunction
// `which`: the counts that may move, one bit each; `must`: those that have to; lo and hi for the lowest of these
task automatic counts(input string what, input logic [5:0] must, input logic [5:0] may, input int lo, input int hi);
    int d; string s = "";
    #22_000_000;                                                     // the frame's end, and the words, one a millisecond
    for (int i = 0; i < 6; i++) begin
        d = cnt(i) - c_was[i]; s = {s, $sformatf(" %0d", d)};
        if (must[i] && (d < lo || d > hi)) err($sformatf("%s: count %0d moved by %0d, not %0d to %0d", what, i, d, lo, hi));
        if (!must[i] && !may[i] && d != 0) err($sformatf("%s: count %0d moved by %0d", what, i, d));
        c_was[i] = cnt(i);
    end
    $display("  %s: tile, Voodoo, panel, writer, HDMI, scanout:%s; pictures %0d, last tile line %0d, least clocks %0d and %0d", what, s,
        rd('h8028) >> 32 & 'hFFFF, rd('h8028) >> 48 & 'h3FF, rd('h8030) & 'hFFFF, rd('h8030) >> 16 & 'hFFFF);
endtask
task automatic at_line(input int l); @(posedge dut.clk iff (`V.line_start && `V.vpos == 10'(l))); #1; endtask
bit pan_stall = 0;
always @(posedge dut.clk) if (pan_stall) begin
    #1 if (`V.vf_pan && `V.vf == 5) force `V.s_waitn = 1'b0; else release `V.s_waitn;
end
task automatic lates();
    int r;
    start_picture();
    // a tilemap over the whole picture, a new character for each 8 pixels, and a panel
    force `V.k_scroll = 32'h0000_0000; force `V.k_ctl = 32'h0001_0000; force `V.k_ctl2 = 32'h0001_0000;
    force `V.k_incx = 32'h1000_0000; force `V.k_incy = 32'h0000_1000;
    force `V.v_live = 1'b1;
    force `V.k_rdata = {15'd0, 4'd0, 13'(`V.k_raddr)};
    `M[CT + 'h8010/8] = {32'd63, 32'h3300_0001};
    // a new session: everything from 0
    `M[CT + 'h30/8] = {32'd0, 32'h0020_0000}; #200_000;
    if (rd('h38) >> 32 != 2) err("the epoch is not acknowledged");
    if (rd('h8020) != 0 || rd('h8028) != 0 || rd('h8030) != 64'hFFFF_FFFF) err("the counts at a session's start");
    repeat (2) @(posedge dut.vid_vs); k_on = 1; #40_000_000;
    foreach (c_was[i]) c_was[i] = 0;
    counts("no fault", 0, 0, 0, 0);
    if ((rd('h8028) >> 32 & 'hFFFF) < 2 || (rd('h8030) & 'hFFFF) == 0 || (rd('h8030) & 'hFFFF) > 7680 || (rd('h8030) >> 16 & 'hFFFF) == 0 || (rd('h8030) >> 16 & 'hFFFF) > 2560) err("the least clocks");
    if (k_ref != 0) err("the bench's own count of tile lines");
    at_line(150); force dut.c_ack = 1'b0; at_line(162); release dut.c_ack;
    counts("port C stands for 12 lines", 6'b000001, 0, 8, 30);
    if (cnt(0) != k_ref || (rd('h8028) >> 48 & 'h3FF) != k_last || (rd('h8030) & 'hFFFF) != 0) err($sformatf("tile lines: %0d late, the last %0d", k_ref, k_last));
    r = k_ref;
    at_line(300); #1000 force dut.bs_waitn = 1'b0; at_line(310); #1000 release dut.bs_waitn;
    counts("port S stands for 10 lines", 6'b000010, 0, 9, 12);
    if ((rd('h8030) >> 16 & 'hFFFF) != 0) err("the Voodoo's least clocks");
    // the row's data come while the next line begins: it is late, the one after it is not begun, and then all is well
    // (what it hangs on is a beat in that very clock)
    at_line(200); force dut.bs_read = 1'b0; force dut.bs_waitn = 1'b0; repeat (2490) @(posedge dut.clk); #1 release dut.bs_waitn; release dut.bs_read;
    counts("a row's data across a line's start", 6'b000010, 0, 1, 2);
    if (beat0 == 0) err("no beat in a line's first clock");
    at_line(60); pan_stall = 1; at_line(61); #500 pan_stall = 0; #1 release `V.s_waitn;
    counts("the panel's row stands", 6'b000100, 6'b000010, 1, 1);
    at_line(100); force dut.w_req = 1'b0; at_line(120); release dut.w_req;
    counts("the writer waits for 20 lines", 6'b001000, 0, 17, 21);
    @(posedge dut.clk_user iff (dut.u_fetch.cur == 11'd100)); force dut.v_rd = 1'b0; #1_000_000 release dut.v_rd;
    counts("the HDMI reader waits for 1 ms", 6'b010000, 0, 95, 110);   // 9.25 us a line, up to 5 lines ahead
    opts(32'h0200_0002); repeat (3) @(posedge dut.v_vs); counts("31 kHz", 0, 0, 0, 0);
    @(posedge dut.v_vs); #5_000_000 force dut.sc_busy = 1'b1; #1_000_000 release dut.sc_busy;
    counts("the scanout's port stands for 1 ms", 6'b100000, 0, 25, 45);
    if (k_ref != r) err("tile lines late with the other faults");
    `M[CT + 'h30/8] = {32'd0, 32'h0030_0000}; #200_000;
    if (rd('h38) >> 32 != 3 || rd('h8020) != 0 || rd('h8028) != 0 || rd('h8030) != 64'hFFFF_FFFF) err("the counts after a new session");
endtask
task automatic the_picture();
    cmd('{16'h001E, 16'h0000, 16'h0200, 0, 0, 0, 0, 0, 0});     // Monitor Type 24 kHz
    frc = 1;
    cmd('{16'h0020, 1280, 16, 32, 48, 720, 4, 5, 20, 16'h0004, 16'h0404, 16'h0000});
    cmd('{16'h0001, 16'h0000});
    wait (dut.run);
    wait (dut.shown); repeat (3) @(posedge hdmi_vs);
    picture("4:3");
    if (part == 1) begin
    cmd('{16'h001E, 16'h0000, 16'h0200, 0, 0, 0, 0, 0, 16'h0200});   // Aspect ratio: Full Screen
    @(posedge hdmi_vs); x0 = 0; pw = 1280; @(posedge hdmi_vs);
    picture("full screen");
    cmd('{16'h001E, 16'h0000, 16'h0200, 0, 0, 0, 0, 0, 0});          // and by bit 7, Pinedra's
    @(posedge hdmi_vs); x0 = 160; pw = 960; @(posedge hdmi_vs);
    picture("4:3 again");
    cmd('{16'h001E, 16'h0080, 16'h0200, 0, 0, 0, 0, 0, 0});
    @(posedge hdmi_vs); x0 = 0; pw = 1280; @(posedge hdmi_vs);
    picture("full screen, bit 7");
    repeat (2) @(posedge dut.vid_vs); #100000;
    cmd('{16'h0023, 0, 0}); if (a != 512) err($sformatf("main is told of a width of %0d", a));
    sel(3'b100); x(16'h0023); for (k = 0; k < 4; k++) x(0); sel(0); if (a != 384) err($sformatf("main is told of a height of %0d", a));
    end else begin
    // main's reset: the session ends, the picture's memory port and all come back
    out(32'h4000_0000); #5000; out(0); #300 out(32'h8000_0000); #100000;
    if (rd('h38) != 64'hFFFF_FFFF_0000_0000) err($sformatf("after main's reset 0x38 is %016x", rd('h38)));
    n_wr = dut.u_hps.fpga_interfaces.n_wr0;
    repeat (3) @(posedge dut.vid_vs);
    if (dbg) $display("dbg: port 0 reset %b, stop %b, wish %b, busy %b, owed %0d, board %b", dut.g0_rst, dut.stop0_s, dut.wish, dut.p0_busy, dut.u_hps.fpga_interfaces.q0.size(), dut.board_reset);
    if (dut.u_hps.fpga_interfaces.n_wr0 < n_wr + 700) err("no picture is written after main's reset");
    @(posedge hdmi_vs);
    picture("after main's reset");
    end
endtask
initial begin #700_000_000 err("time is up"); $display("top: FAIL"); $finish; end
endmodule
