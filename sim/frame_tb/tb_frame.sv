// SPDX-License-Identifier: GPL-3.0-or-later
//
// The picture's way to HDMI: pic_writer, pic_port, the framework's mem_guard, vid_geom, vid_fetch and vid_scale, on the
// clocks the top level has, a memory with random waits on port 0, and vid_meter beside them; the analog output's
// scanout (480p) reads the same pictures through scan_port, and each of its fields has to be one of them too.
//
//     sim/frame_tb/run.sh CASE [+frames=N] [+seed=N] [+cut] [+fault=N]
//
// +case  0 the 24 kHz raster, 512 x 384; 1 the same at 15 kHz, interlaced, bob; 2 weave; 3 NBA's, 600 x 236
// +cut   the port's users are reset at random moments (the guard ends what is under way), the raster too: some 80 times,
//        for what happens on the port
// +calm  one such reset every 125 ms, the port's and the raster's in turn: 90 ms after it the picture must be right
// +fault 1 the odd field a row too high in the reference, 2 a wrong pixel in it: both must fail
//
// The source is noise that differs from field to field. The scaler is set to nearest pixels in a 1440 x 1080 picture,
// so every pixel on HDMI is one of the source's: each HDMI frame has to be, all of it, one field (bob) or the even and
// the odd field of one frame (weave), by the rows ascal_hornet.vhd shows (o_aline): the even field's line n on rows 2n
// and 2n + 1, the odd's on 2n + 1 and 2n + 2. Row 0 of an odd field, which there is an older field's, is its first line.

`timescale 1ns/1ps
module tb_frame;
int  cs = 0, frames = 8, fault = 0;
bit  cut = 0, calm = 0;
realtime tcut = 0;
logic clk = 0, uclk = 0, pclk = 0;
always #7.8125 clk = !clk;
always #5.003  uclk = !uclk;
always #3.367  pclk = !pclk;

// ---- the raster (hornet_board's two, and the slow one) ----
logic rst = 1, vrst = 1;
int   lclk = 0, hp = 0, ph = 0, vp = 0;
bit   fld = 0;
wire  il = cs == 1 || cs == 2;
int   PD, LC, W, H, XO, YO, HS, VT, VS;
initial begin
    void'($value$plusargs("case=%d", cs)); void'($value$plusargs("frames=%d", frames)); void'($value$plusargs("fault=%d", fault));
    cut = $test$plusargs("cut") != 0; calm = $test$plusargs("calm") != 0;
    case (cs)
    0:       begin PD = 4; LC = 2560; W = 512; H = 384; XO = 41; YO = 27; HS = 600; VT = 428; VS = 424; end
    1, 2:    begin PD = 5; LC = 4174; W = 512; H = 192; XO = 54; YO = 30; HS = 730; VT = 263; VS = 254; end
    default: begin PD = 5; LC = 4070; W = 600; H = 236; XO = 68; YO = 20; HS = 750; VT = 262; VS = 259; end
    endcase
end
int   fieldno = 0;                               // counts the fields; pixels are of this one
function automatic logic [23:0] px(input int f, input int l, input int x);
    logic [31:0] h = 32'(f * 32'h9E3779B1) ^ 32'(l * 32'h85EBCA77) ^ 32'(x * 32'hC2B2AE3D);
    h ^= h >> 15; h *= 32'h2545F491; h ^= h >> 13;
    return h[23:0];
endfunction
logic        ce = 0, de = 0, hs = 0, vs = 0, f1 = 0;
logic [23:0] rgb = 0;
wire  o_half = lclk >= 2087;
always_ff @(posedge clk) begin
    ce <= 0;
    if (vrst) begin lclk <= 0; hp <= 0; ph <= 0; vp <= 0; fld <= 0; f1 <= 0; end
    else begin
        if (lclk == LC - 1) begin
            lclk <= 0; hp <= 0; ph <= 0;
            if (il ? vp == (fld ? 261 : 262) : vp == VT - 1) begin vp <= 0; fld <= il && !fld; fieldno++; end
            else vp <= vp + 1;
            if (il && vp == 256) f1 <= !fld;
        end else begin
            lclk <= lclk + 1;
            if (ph == PD - 1) begin ph <= 0; hp <= hp + 1; end else ph <= ph + 1;
        end
        if (ph == 1) begin
            ce  <= 1;
            de  <= hp >= XO && hp < XO + W && vp >= YO && vp < YO + H;
            hs  <= hp >= HS;
            vs  <= il ? (vp == 254 ? fld || o_half : vp > 254 && (vp != 262 || !o_half)) : vp >= VS;
            rgb <= px(fieldno, vp - YO, hp - XO);
        end
    end
end

// ---- the blocks ----
logic [31:0] fb_base, f_base;
logic [11:0] fb_w, fb_h, f_w, f_h, g_y0, g_ph;
logic [13:0] f_stride;
logic [12:0] g_x0, g_pw;
logic [1:0]  g_hmode, g_vmode;
logic [25:0] g_hstep, g_vstep;
logic        shown, vbl, fl, wt, stop = 0, g0_rst, prst = 1;
logic        w_req, w_gnt, w_we, w_busy, w_last, v_rd, v_busy, u_rd, u_we, u_busy, p_rd, p_we, p_busy, v_dr, p_dr = 0;
logic [27:0] w_addr, v_addr, u_addr, p_addr;
logic [7:0]  w_bcnt, v_bcnt, u_bcnt, p_bcnt;
logic [127:0] w_din, p_din, v_dout, p_dout = 0;
logic [15:0] p_be;
logic [10:0] want;
logic [4:0]  lb_we; logic [7:0] lb_wa; logic [191:0] lb_wd; logic [9:0] lb_off;
logic [23:0] o_rgb; logic o_hs, o_vs, o_de;
logic [287:0] vmeas;
logic        r_dr, y_rd, y_busy, y_dr, sc_run = 0, sc_idle, sc_soon, sc_ce, sc_vs, sc_de, sc_rd, sc_busy, sc_dr, a_have, sc_under;
logic [27:0] y_addr;
logic [7:0]  y_bcnt, sc_bcnt, sc_r, sc_g, sc_b;
logic [28:0] sc_addr;
logic [63:0] sc_dout;
logic [1:0]  a_buf;
logic [11:0] a_w, a_h;
logic [2:0]  g0_s = '1;
always_ff @(posedge clk) begin g0_s <= {g0_s[1:0], g0_rst}; sc_run <= !rst && !g0_s[2] && (sc_run || sc_idle); end
scanout u_scan (.clk, .rst(~sc_run), .cfg_31k(1'b1), .cfg_50hz(1'b0), .cfg_lines(2'd0), .cfg_hpos(5'd0), .cfg_vpos(5'd0), .cfg_blend(2'd0),
    .cfg_scan(80'd0), .cfg_area(5'd0), .fb_base({9'd0, a_buf, 21'd0}), .fb_w(a_w), .fb_h(a_h), .fb_stride(14'd4096), .m_rd(sc_rd), .m_addr(sc_addr),
    .m_bcnt(sc_bcnt), .m_busy(sc_busy), .m_dout(sc_dout), .m_dout_ready(sc_dr), .vid_r(sc_r), .vid_g(sc_g), .vid_b(sc_b), .vid_hs(), .vid_vs(sc_vs),
    .vid_de(sc_de), .vid_f1(), .vid_ce(sc_ce), .underrun(sc_under), .shown_base(), .soon(sc_soon), .taken(), .retimed());
scan_port u_sport (.clk, .rst(g0_s[2] | rst), .s_rd(sc_rd), .s_addr(sc_addr), .s_bcnt(sc_bcnt), .s_busy(sc_busy), .s_dout(sc_dout), .s_dout_ready(sc_dr),
    .idle(sc_idle), .mclk(uclk), .mrst(g0_rst), .m_rd(y_rd), .m_addr(y_addr), .m_bcnt(y_bcnt), .m_busy(y_busy), .m_dout(v_dout), .m_dout_ready(y_dr));
pic_writer u_pic (.clk, .rst, .vrst, .ce, .de, .vs, .f1, .rgb, .weave(cs == 2), .out_w(g_pw[11:0]), .out_h(g_ph), .taken(f_base[22:21]), .vbl,
    .fb_base, .fb_w, .fb_h, .shown, .fresh(), .a_use(1'b1), .a_take(sc_soon || !sc_run), .a_buf, .a_w, .a_h, .a_have, .mclk(uclk), .mrst(g0_rst), .m_req(w_req), .m_gnt(w_gnt), .m_we(w_we), .m_addr(w_addr),
    .m_bcnt(w_bcnt), .m_din(w_din), .m_busy(w_busy), .m_last(w_last));
pic_port u_p0 (.clk(uclk), .rst(g0_rst), .r_rd(v_rd), .r_addr(v_addr), .r_bcnt(v_bcnt), .r_busy(v_busy), .r_dr(r_dr),
    .s_rd(y_rd), .s_addr(y_addr), .s_bcnt(y_bcnt), .s_busy(y_busy), .s_dr(y_dr), .p_dr(v_dr), .w_req, .w_gnt, .w_we,
    .w_addr, .w_bcnt, .w_busy, .w_last, .p_rd(u_rd), .p_we(u_we), .p_addr(u_addr), .p_bcnt(u_bcnt), .p_busy(u_busy));
mem_guard #(.AW(28), .DW(128)) u_g0 (.clk(uclk), .rst(1'b0), .stop, .u_rst(g0_rst), .u_rd, .u_we, .u_addr, .u_bcnt, .u_din(w_din),
    .u_be(16'hFFFF), .u_busy, .u_dout(v_dout), .u_dout_ready(v_dr), .p_rd, .p_we, .p_addr, .p_bcnt, .p_din, .p_be, .p_busy, .p_dout,
    .p_dout_ready(p_dr));
vid_geom u_geom (.clk, .rst, .vbl, .fb_base, .fb_w, .fb_h, .fb_stride(14'd2048), .m_w(12'd1920), .m_h(12'd1080), .m_rep(1'b0), .set_w(12'd0),
    .set_h(12'd0), .free_scale(1'b0), .fill(1'b0), .ar_x(12'd4), .ar_y(12'd3), .ar_px(1'b0), .flt(1'b0), .f_base, .f_stride, .f_w, .f_h,
    .g_x0, .g_pw, .g_y0, .g_ph, .g_hmode, .g_vmode, .g_hstep, .g_vstep, .ok());
vid_fetch u_fetch (.clk(uclk), .rst(g0_rst), .f_base, .f_stride, .f_w, .f_h, .fl, .want, .wt, .m_rd(v_rd), .m_addr(v_addr), .m_bcnt(v_bcnt),
    .m_busy(v_busy), .m_dout(v_dout), .m_dout_ready(r_dr), .lb_we, .lb_wa, .lb_wd, .lb_off);
vid_scale u_scale (.clk(pclk), .rst(prst), .t_hact(13'd1920), .t_hfp(13'd88), .t_hs(13'd44), .t_hbp(13'd148), .t_vact(12'd1080), .t_vfp(12'd4),
    .t_vs(12'd5), .t_vbp(12'd36), .f_w, .g_x0, .g_pw, .g_y0, .g_ph, .g_hmode, .g_vmode, .g_hstep, .g_vstep, .black(!shown), .fwait(1'b0),
    .fl, .want, .wt, .wclk(uclk), .lb_we, .lb_wa, .lb_wd, .lb_off, .tclk(clk), .t_we(1'b0), .t_wa(9'd0), .t_wd(10'd0),
    .rgb(o_rgb), .rgb_m(), .hs(o_hs), .vs(o_vs), .de(o_de), .de_e(), .vs_e(), .vbl);
vid_meter #(.CLK_MHZ(64)) u_meter (.clk, .rst, .ce, .hs, .vs, .de, .f1, .hdmi_vs(o_vs), .fb_w(12'd0), .fb_h(12'd0), .retimed(1'b0), .fill(1'b0),
    .hold(1'b0), .vmeas);

// ---- port 0: four buffers of 2 MB from 0x20000000, and what may not happen on it ----
logic [127:0] mem [0:524287];
longint qa[$]; int qt[$], t = 0, wleft = 0, bad = 0, nw = 0, nr = 0, cuts = 0;
logic [27:0] wadr;
logic busy_r = 0;
assign p_busy = busy_r;
task automatic err(input string m); bad++; if (bad < 12) $display("  %0t: %s", $time, m); endtask
always_ff @(posedge uclk) begin
    t <= t + 1;
    busy_r <= $urandom_range(0, 3) == 0;
    if (p_rd && p_we) err("a read and a write at once");
    if (p_rd && !p_busy) begin
        nr++;
        if (wleft != 0) err("a read inside a write burst");
        if (p_bcnt == 0 || p_bcnt > 128) err("a read's length");
        for (int k = 0; k < int'(p_bcnt); k++) begin qa.push_back(longint'(p_addr) + k); qt.push_back(t + 12); end
    end
    if (p_we && !p_busy) begin
        if (wleft == 0) begin
            nw++;
            wleft = int'(p_bcnt); wadr = p_addr;
            if (p_bcnt == 0 || p_bcnt > 128) err("a write's length");
        end else if (p_be != 0 && (p_addr != wadr - 28'(int'(p_bcnt) - wleft))) err("the address moves in a burst");
        if (wadr < 28'h200_0000 || wadr >= 28'h208_0000) err($sformatf("a write at %h", wadr));
        else if (p_be == 16'hFFFF) mem[19'(wadr - 28'h200_0000)] <= p_din;
        else if (p_be != 0) err("a part of a word");
        wadr = wadr + 28'd1; wleft--;
    end
    p_dr <= 0;
    if (qa.size() != 0 && qt[0] <= t && $urandom_range(0, 7) != 0) begin
        automatic longint a = qa.pop_front(); void'(qt.pop_front());
        p_dr <= 1; p_dout <= (a >= 'h2000000 && a < 'h2080000) ? mem[19'(a - 'h2000000)] : '1;
    end
end
always_ff @(posedge uclk) if (cut) begin
    stop <= !rst && (stop ? $urandom_range(0, 9) != 0 : $urandom_range(0, 400000) == 0);
    if (stop && !$past(stop)) cuts++;
end

// ---- HDMI's frames ----
int ox = 0, oy = 0, nf = 0, good = 0, bframes = 0, first = 2;
logic pde = 0, pvs = 0;
logic [23:0] pic [0:1079][0:1439];
bit   seen_lit = 0;
longint sh, sv;
int  used[$];
function automatic int fieldof(input int r, input int e);     // the field a row is of, e the newest one's number
    return cs == 2 ? (r % 2 == 1 ? e : e - 1) : e;
endfunction
function automatic int lineof(input int r, input bit odd);
    int q = fault == 1 ? r + 1 : r;
    if (cs == 0 || cs == 3) return r;
    if (cs == 2) return r / 2;
    return odd ? (q == 0 ? 0 : (q - 1) / 2) : r / 2;
endfunction
bit odd_of [int];
always @(posedge clk) if (vp == YO && lclk == 0) odd_of[fieldno] = f1;
always_ff @(posedge pclk) if (!prst) begin
    pde <= o_de; pvs <= o_vs;
    if (o_de) begin
        if (ox >= 240 && ox < 1680 && oy < 1080) pic[oy][ox - 240] <= o_rgb;
        else if (o_rgb != 0) err("light beside the picture");
        ox++;
    end
    if (!o_de && pde) begin if (ox != 1920) err("a line's length"); ox = 0; oy++; end
    if (o_vs && !pvs) begin
        automatic int hit = -1, sw = W, shh = il ? 2 * H : H, miss;
        sh = (longint'(sw) << 20) / 1440; sv = (longint'(shh) << 20) / 1080;
        nf++;
        if (shown && seen_lit && oy == 1080) begin
            for (int e = fieldno; e > fieldno - 7 && e >= 0 && hit < 0; e--) begin
                automatic bit odd = odd_of.exists(e) ? odd_of[e] : 0;
                if (cs == 2 && !odd) continue;
                miss = 0;
                for (int y = 0; y < 1080 && miss == 0; y++) begin
                    automatic int r = int'((longint'(2 * y + 1) * sv) >> 21);
                    for (int x = 0; x < 1440 && miss == 0; x++)
                        if (pic[y][x] != (px(fieldof(r, e), lineof(r, odd), int'((longint'(2 * x + 1) * sh) >> 21)) ^ 24'(fault == 2 && y == 700 && x == 3))) begin
                            miss = 1;
                            if (y > 3 && !cut && !calm) $display("  frame %0d, field %0d: the first wrong pixel at %0d, %0d", nf, e, x, y);
                        end
                end
                if (miss == 0) begin hit = e; used.push_back(e); end
            end
            if (hit >= 0) good++; else begin if (cut || (calm && $realtime - tcut < 90_000_000)) bframes++; else err($sformatf("HDMI's frame %0d is no field's", nf)); end
        end
        seen_lit = shown;
        oy = 0;
        if (nf == frames + first) finish_it();
    end
end

// ---- the scanout's fields ----
int  sx = 0, sy = 0, sgood = 0, sbad = 0, sunder = 0;
logic sde = 0, svs = 0, slit = 0;
logic [23:0] spic [0:479][0:639];
always_ff @(posedge clk) begin
    if (sc_under && !cut && !calm) begin sunder++; err("the scanout's line is late"); end
    if (!sc_run) begin sx = 0; sy = 0; sde <= 0; slit = 0; end
    else if (sc_ce) begin
        sde <= sc_de; svs <= sc_vs;
        if (sc_de) begin if (sx < 640 && sy < 480) spic[sy][sx] <= {sc_r, sc_g, sc_b}; sx++; end
        else if (sde) begin sx = 0; sy++; end
        if (sc_vs && !svs) begin
            automatic int hit = -1, shh = il ? 2 * H : H, miss;
            if (slit && sy == 480) begin
                for (int e = fieldno; e > fieldno - 7 && e >= 0 && hit < 0; e--) begin
                    automatic bit odd = odd_of.exists(e) ? odd_of[e] : 0;
                    if (cs == 2 && !odd) continue;
                    miss = 0;
                    for (int y = 0; y < 480 && miss == 0; y++) begin
                        automatic int r = y * shh / 480;
                        for (int x = 0; x < 640 && miss == 0; x++)
                            if (spic[y][x] != px(fieldof(r, e), lineof(r, odd), x * W / 640)) miss = 1;
                    end
                    if (miss == 0) hit = e;
                end
                if (hit >= 0) sgood++; else begin sbad++; if (!cut && !(calm && $realtime - tcut < 90_000_000)) err("a field of the scanout's is no picture"); end
            end
            slit = shown && nf > 3; sy = 0;
        end
    end
end

task automatic finish_it();
    automatic int hdr_w, hdr_h, distinct = 0;
    automatic logic [127:0] h0 = mem[0];
    automatic logic [287:0] m = vmeas;
    foreach (used[k]) if (k == 0 || used[k] != used[k-1]) distinct++;
    hdr_w = {h0[55:48], h0[63:56]}; hdr_h = {h0[71:64], h0[79:72]};
    if (h0[15:0] != 16'h0101 || {h0[23:16], h0[31:24]} != 2048 || {h0[87:80], h0[95:88]} != 2048 || hdr_w != W || hdr_h != (il ? 2 * H : H)
        || {h0[103:96], h0[111:104]} != 1440 || {h0[119:112], h0[127:120]} != 1080) err($sformatf("the first buffer's header %h", h0));
    if (!cut && (!calm || $realtime - tcut > 90_000_000)) begin
        $display("  meter: %0d x %0d%s, a line %0d, a field %0d, active %0d (10 ns), HDMI's %0d; %0d clocks a line active, %0d a pixel, %0d before, %0d lines",
            m[47:16], m[79:48], m[8] ? " interlaced" : "", m[111:80], m[143:112], m[175:144], m[207:176], m[239:208], m[255:240], m[271:256], m[287:272]);
        if (m[47:16] != W || m[79:48] != (il ? 2 * H : H) || m[8] != il || int'(m[239:208]) - W * PD > 8 || int'(m[239:208]) - W * PD < -8 || m[255:240] != PD
            || int'(m[111:80]) - LC * 100 / 64 > 1 || int'(m[111:80]) - LC * 100 / 64 < -1 || int'(m[175:144]) - W * PD * 100 / 64 > 13
            || int'(m[175:144]) - W * PD * 100 / 64 < -13) err("the measurements");
    end
    $display("  scanout: %0d fields right, %0d not", sgood, sbad); if (!cut && sgood < 2) err("the scanout's fields");
    $display("case %0d%s: %0d HDMI frames right, %0d not, of %0d fields; %0d bursts written, %0d read, %0d resets; %0d errors: %s", cs, cut ? ", cut" : calm ? ", calm" : "",
        good, bframes, distinct, nw, nr, cuts, bad, bad == 0 && good >= (cut ? 1 : calm ? 8 : cs == 2 ? frames - 5 : frames - 3) && distinct > 1 && (cuts != 0 || !(cut || calm)) ? "PASS" : "FAIL");
    $finish;
endtask

initial begin
    #300 rst = 0; vrst = 0; prst = 0;
    if (cut) forever begin #(30_000_000 + $urandom_range(0, 9_000_000)) vrst = 1; #3000 vrst = 0; end
    if (calm) for (int k = 0; ; k++) begin
        #(120_000_000 + $urandom_range(0, 9_000_000)) tcut = $realtime; cuts++;
        if (k % 2 == 0) begin @(posedge uclk) stop <= 1; #200 @(posedge uclk) stop <= 0; end
        else begin vrst = 1; #3000 vrst = 0; end
    end
end
endmodule
