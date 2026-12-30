// SPDX-License-Identifier: GPL-3.0-or-later
//
// Hornet's picture: the Voodoo's displayed buffer through its CLUT, with the K037122's
// rotate/zoom tilemap over it (hornet.cpp screen_update: voodoo update, then k037122 tile_draw).
//
// Screen: the board's line of pixels (hpix, a pixel every 4 or 5 clocks); v_width x v_height visible
// from the Voodoo's back porch (xoffs, yoffs), as MAME's recompute_video_timing sets its screen
// (voodoo.cpp:2749-2750).
// Each visible line is built while the line before it is shown, into one of two line buffers:
//   Voodoo   the displayed buffer's row (line - yoffs): port S in bursts of at most 256 words (the
//            DDR3 port's 128 beats), two words (four pixels) into the line buffer as each beat comes back.
//   panel    the ARM's 132 x 70 pixels (PAN_*), RGB565 in its own memory: after the Voodoo row, over
//            it in the line buffer, and the K037122 is not shown there. The word at PAN_CTL (bit 0
//            on, 31:3 the address) is read once a frame, before line 0. Through the CLUT, as the row.
//   K037122  per pixel, the tilemap position (cx, cy) = start + x * incx + y * incy in 16.16,
//            x and y the raster position (x from xoffs)
//            (k037122.cpp tile_draw, tilemap.cpp draw_roz_core without wraparound): outside the
//            map, or pen 0, is transparent. Tile words and the palette from the K037122 SRAM
//            (k_raddr/k_rdata, one clock), the character RAM on port C a tile row (four words,
//            eight pixels) at a time. A pixel a clock while its tile and row are in hand, the
//            palette read one clock and written the next. The start of each line and each pixel's
//            position come from adders, not multiplies.
// Interlaced (il: the game's 24 kHz picture at 15 kHz, hornet_board's second raster): a line of the
// field is every other line of the picture, from line fld on. v_height, v_yoffs and v_xoffs are the
// field's; k_xoffs and k_yoffs the game's, which the K037122's positions count from.
// The K037122 draws from the registers as they are when a line is built; MAME draws the whole
// frame with the registers at the end of it.
//
// Voodoo colours go through the CLUT as MAME's voodoo update builds its pens: per channel, the
// 33 CLUT entries interpolated at 1/8 steps (voodoo.cpp:858-889), rebuilt after a CLUT write.

module hornet_video (
    input  logic        clk,
    input  logic        reset,

    input  logic        run,            // the raster is running
    input  logic        il, fld,
    input  logic        line_0,         // the line's first clock
    input  logic [9:0]  hpix,           // pixel within the line, and clock within the pixel
    input  logic [2:0]  pph,
    input  logic [9:0]  vpos,
    input  logic        border,         // the white border for a light gun's camera
    input  logic [11:0] vtotal,

    // K037122 registers (k037122.cpp: 0x20 scroll, 0x24 incyx/incyy, 0x28 incxx/incxy,
    // 0x30 control, 0x34 origin and CLUT position)
    input  logic [31:0] k_scroll, k_incy, k_incx, k_ctl, k_ctl2,
    output logic [14:0] k_raddr,
    input  logic [31:0] k_rdata,

    // port C: K037122 character RAM, a tile row of four words (word address, 4-aligned): word k
    // of the row in c_rdata[32k+31:32k]
    output logic        c_req,
    output logic [18:0] c_addr,
    input  logic        c_ack,
    input  logic [127:0] c_rdata,

    // port S: the Voodoo's frame buffer, an Avalon-MM read master (hornet_ddr3's kind): byte
    // address (its low 28 bits: 0x3xxxxxxx) of a 32-bit word, a burst of s_burst words, data at s_rvalid
    output logic        s_read,
    output logic [27:0] s_addr,
    output logic [10:0] s_burst,
    input  logic        s_waitn,
    input  logic        s_rvalid,
    input  logic [31:0] s_rdata,
    input  logic [31:0] s_rdata_hi,     // wide (hornet_ddr3 WIDE): a beat, two words, a clock

    input  logic        v_live,         // the game has swapped a buffer in since reset: black until then
    input  logic [25:0] v_base,         // front buffer (vraster buffer0Base): a line takes it as its build starts
    output logic [25:0] v_shown,        // ... the last line's
    input  logic [15:0] v_stride,       // pixels per row
    input  logic [9:0]  v_xoffs,        // backPorch.horizontal + 2 (voodoo.cpp:2418)
    input  logic [9:0]  v_yoffs,        // backPorch.vertical
    input  logic [9:0]  v_width,        // videoDimensions.xwidth, 640 at most
    input  logic [9:0]  v_height,       // ... .yheight
    input  logic [9:0]  k_xoffs, k_yoffs,
    input  logic [9:0]  hs_start,       // first pixel of the hsync pulse, which ends the line
    input  logic        vs_now,

    // CLUT entry writes (clutData, or a state load): index 0-32, 0x00RRGGBB
    input  logic        clut_we,
    input  logic [5:0]  clut_idx,
    input  logic [23:0] clut_data,

    output logic        vid_ce,         // pixel clock enable
    output logic        vid_de,
    output logic [9:0]  vid_x,
    output logic [9:0]  vid_y,
    output logic [7:0]  vid_r, vid_g, vid_b,
    output logic        vid_hb, vid_vb, // blanking: outside the visible window
    output logic        vid_hs, vid_vs,
    output logic        overrun,        // pulse: the line being built was not finished in time

    // lines checked as they begin to be shown, each against what was built for it (late_count.sv)
    output logic [2:0]  late,           // pulses: the K037122's line, the Voodoo's row, the panel's was not there
    output logic [9:0]  late_line,      // ... which line
    output logic        ready,          // pulse: a line was checked; how long ago, in clocks, each was finished (0: not)
    output logic [13:0] ready_k, ready_v,
    output logic        checked         // pulse: a frame begins whose lines are checked
);

localparam logic [27:0] FB_BASE = 28'hF40_0000;     // vraster's
localparam logic [27:0] PAN_CTL = 28'h100_8010;
localparam int PAN_X = 372, PAN_W = 132, PAN_Y = 8, PAN_H = 70;     // x and width in fours

// ------------------------------------------------------------------------------------------
// CLUT and its per-channel tables
// ------------------------------------------------------------------------------------------

logic [23:0] clut [33];
logic [7:0]  rtab [32], gtab [64], btab [32];
logic        tab_busy;
logic [6:0]  tab_i;                     // 0-31 red/blue, 32-95 green

// a * (8 - f) + b * f, >> 3, with a 3-bit f: 8a + (b - a) f from shifts
function automatic logic [7:0] lerp8(input logic [7:0] a, input logic [7:0] b, input logic [2:0] f);
    logic signed [12:0] d, s;
    d = $signed({5'b0, b}) - $signed({5'b0, a});
    s = $signed({2'b0, a, 3'b0});
    if (f[0]) s = s + d;
    if (f[1]) s = s + (d <<< 1);
    if (f[2]) s = s + (d <<< 2);
    lerp8 = s[10:3];
endfunction

// MAME's clut[32] kludge: 0 with clut[31] non-zero reads as white (voodoo.cpp:862-863)
function automatic logic [23:0] clut_at(input logic [5:0] i);
    if (i == 6'd32 && clut[32] == 24'h0 && clut[31] != 24'h0) clut_at = 24'hFFFFFF;
    else clut_at = clut[i];
endfunction

// the tables rebuilt after a CLUT write, an entry a clock in two steps: the two CLUT entries
// (p_*), then the interpolation and the table write
logic        p_v;
logic [6:0]  p_i;
logic [2:0]  p_f;
logic [23:0] p_e0, p_e1;
always_ff @(posedge clk) begin
    p_v <= 1'b0;
    if (reset) begin
        tab_busy <= 1'b1; tab_i <= 7'd0;
        // MAME's power-on CLUT (voodoo.cpp:994-996): a grey ramp of pal5bit(n), entry 32 white.
        // gradius4 runs with it: MAME snapshots at frames 140, 195, 625 and 2150 all hold it.
        for (int n = 0; n < 32; n++) clut[n] <= {3{5'(n), 3'(n >> 2)}};
        clut[32] <= 24'hFFFFFF;
    end else begin
        if (clut_we && clut_idx <= 6'd32) begin
            clut[clut_idx] <= clut_data;
            tab_busy <= 1'b1; tab_i <= 7'd0;
        end else if (tab_busy) begin
            logic [7:0] c;
            if (tab_i < 7'd32) c = {tab_i[4:0], tab_i[4:2]};                       // pal5bit
            else c = {6'(tab_i - 7'd32), 2'(6'(tab_i - 7'd32) >> 4)};             // pal6bit
            p_v <= 1'b1; p_i <= tab_i; p_f <= c[2:0];
            p_e0 <= clut_at({1'b0, c[7:3]}); p_e1 <= clut_at({1'b0, c[7:3]} + 6'd1);
            if (tab_i == 7'd95) tab_busy <= 1'b0;
            tab_i <= tab_i + 7'd1;
        end
    end
    if (p_v) begin
        if (p_i < 7'd32) begin
            rtab[p_i[4:0]] <= lerp8(p_e0[23:16], p_e1[23:16], p_f);
            btab[p_i[4:0]] <= lerp8(p_e0[7:0],   p_e1[7:0],   p_f);
        end else
            gtab[6'(p_i - 7'd32)] <= lerp8(p_e0[15:8], p_e1[15:8], p_f);
    end
end

// ------------------------------------------------------------------------------------------
// Line buffers: [bank][x]
// ------------------------------------------------------------------------------------------

// block RAMs, {bank, x}: written a clock after the builders ask, read by the output. Instanced:
// inferred, Quartus retimed vbuf's read register into the CLUT lookup and built it from registers
logic        vb_we, kb_we;
logic [8:0]  vb_wa;                     // {bank, beat}: four pixels a beat
logic [11:0] kb_wa;                     // {bank, x}
logic [63:0] vb_wd;
logic [16:0] kb_wd;
logic [63:0] vb_q;
logic [16:0] kb_q;

// ------------------------------------------------------------------------------------------
// Line build: the Voodoo row during the line before; the K037122 row up to three lines ahead,
// into four banks, so a line of tile-row misses borrows time from the hits after it
// ------------------------------------------------------------------------------------------

wire        line_start = run && line_0;
wire [9:0]  next_line = ({2'b0, vpos} + 12'd1 >= vtotal) ? 10'd0 : vpos + 10'd1;
wire        next_vis = next_line >= v_yoffs && next_line < v_yoffs + v_height;
logic [9:0] b_line;                     // the K037122 line being built
logic [1:0] b_bank;
logic [9:0] bl;                         // the next K037122 line to take
// bl's distance after the line shown, modulo the frame: 1-3 it may be built, 0 or a line or more
// behind (an overrun) it is skipped
wire [11:0] bl_d = ({2'b0, bl} >= {2'b0, vpos}) ? {2'b0, bl} - {2'b0, vpos} : {2'b0, bl} + vtotal - {2'b0, vpos};
wire        bl_ahead = bl_d >= 12'd1 && bl_d <= 12'd3;
wire        bl_late = bl_d == 12'd0 || bl_d + 12'd16 > vtotal;
wire        bl_vis = bl >= v_yoffs && bl < v_yoffs + v_height;
wire        vpos_vis = vpos >= v_yoffs && vpos < v_yoffs + v_height;

// K037122 frame parameters (k037122.cpp tile_draw), taken once a frame, four lines before the first
// visible one: MAME draws a frame with one set, and the host writes them some time after vblank
logic        fp_have;                   // this frame's are taken
logic [31:0] fp_incy, fp_incx;
logic        fp_map128, fp_ctl2_2;
wire         fp_take = run && !fp_have && bl == 10'd0 && {1'b0, vpos} + 11'd4 >= {1'b0, v_yoffs} && vpos < v_yoffs + v_height;
wire        map128 = fp_map128;
wire signed [15:0] scrollx = k_scroll[31:16];
wire signed [15:0] scrolly_raw = k_scroll[15:0];
wire signed [15:0] scrolly = k_ctl2[16] ? scrolly_raw : scrolly_raw - (k_ctl[16] ? 16'sh2000 : 16'sh1000);
wire [31:0] startx = {{4{scrollx[15]}}, scrollx, 12'h0};
wire [31:0] starty = {{4{scrolly[15]}}, scrolly, 12'h0};
wire [31:0] incxx = {{12{fp_incx[31]}}, fp_incx[31:16], 4'h0};
wire [31:0] incxy = {{12{fp_incx[15]}}, fp_incx[15:0], 4'h0};
// the 128x128 map takes incyx unshifted (k037122.cpp:170), MAME_KLUDGES.md
wire [31:0] incyx = map128 ? {{16{fp_incy[31]}}, fp_incy[31:16]} : {{12{fp_incy[31]}}, fp_incy[31:16], 4'h0};
wire [31:0] incyy = {{12{fp_incy[15]}}, fp_incy[15:0], 4'h0};
wire [14:0] tile_base = fp_ctl2_2 ? 15'h0000 : 15'h2000;   // words
wire [14:0] pal_base  = fp_ctl2_2 ? 15'h6000 : 15'h0000;

// position of raster pixel (xoffs, line): start + xoffs * inc(x) + line * inc(y), by additions:
// a frame's first line's, then one a line, or two interlaced.
logic [31:0] row_cx, row_cy;            // for bl
logic [9:0]  xi_n, yi_n;                // additions of inc(x), then inc(y), still to make

// ---------------------------------------------------------------- Voodoo row
typedef enum logic [2:0] { VF_IDLE, VF_ZERO, VF_ADDR, VF_MORE, VF_PAN, VF_REQ, VF_DATA } vf_t;
vf_t         vf;
logic [8:0]  vf_w;                      // next word of the line
wire  [7:0]  row_beats = v_width[9:2] + 8'(|v_width[1:0]);
wire  [7:0]  row_last = row_beats - 8'd1;
logic        vf_bank;
logic [25:0] v_rowoff;                  // the next line's row in its buffer, bytes
logic        vf_ctl, vf_pan;            // the burst is the panel's word, its row
logic [8:1]  vf_last;                   // the burst's last beat in the line
logic        pan_on;
logic [27:3] pan_a;                     // the panel's row
logic [6:0]  pan_y;                     // the picture's row being built, up to 127
logic [1:0]  pan_l;                     // the line buffer's bank has a panel row
wire         pan_row = pan_on && pan_y >= 7'(PAN_Y) && pan_y < 7'(PAN_Y + PAN_H);

assign s_read  = vf == VF_REQ;

// ---------------------------------------------------------------- K037122 row
typedef enum logic [2:0] { KF_IDLE, KF_RUN, KF_TILE, KF_CHAR, KF_END } kf_t;
kf_t         kf;
logic [9:0]  kf_x;
logic [31:0] cx, cy;
logic [13:0] kf_tidx;                   // tile of kf_tile
logic        kf_thave;
logic [31:0] kf_tile;
logic [16:0] kf_rwa;                    // row held in kf_row (word address / 4)
logic        kf_rhave;
logic [127:0] kf_row;
logic        kp_we, kp_pal;             // the pixel written next clock: transparent, or the palette
logic [9:0]  kp_x;                      // word read this clock

wire [10:0] px = cx[26:16];
wire [10:0] py = cy[26:16];
wire [13:0] ti = map128 ? {py[9:3], px[9:3]} : {py[8:3], px[10:3]};
wire        inmap = map128 ? (cx[31:26] == 6'd0 && cy[31:26] == 6'd0)       // 1024 x 1024
                           : (cx[31:27] == 5'd0 && cy[31:25] == 7'd0);      // 2048 x 512
// character byte: tile * 128 + row * 16 + {2,0,6,4,10,8,14,12}[column] after the flips, in
// MAME's host byte order (little-endian words; k037122.cpp gfx layout, MSB-first planes)
wire [2:0]  cxx = kf_tile[22] ? ~cx[18:16] : cx[18:16];
wire [2:0]  cyy = kf_tile[23] ? ~cy[18:16] : cy[18:16];
wire [16:0] rwa = {kf_tile[13:0], cyy};
wire [31:0] rword = kf_row[32 * cxx[2:1] +: 32];
wire [7:0]  cpen = cxx[0] ? rword[7:0] : rword[23:16];
wire        k_thit = kf_thave && kf_tidx == ti;
wire        k_rhit = kf_rhave && kf_rwa == rwa;

assign c_req  = kf == KF_CHAR;
assign c_addr = {kf_rwa, 2'b00};
always_comb
    if (kf == KF_RUN && inmap && k_thit) k_raddr = pal_base + {2'b0, kf_tile[21:17], cpen};
    else                                 k_raddr = tile_base + {1'b0, ti};

always_ff @(posedge clk) begin
    if (reset) begin
        vf <= VF_IDLE; kf <= KF_IDLE; overrun <= 1'b0;
        // out of range: the first step wraps to line 0 and takes its start values then
        bl <= 10'h3FF; xi_n <= 10'd0; yi_n <= 10'd0; fp_have <= 1'b0;
        pan_on <= 1'b0; pan_l <= 2'b00; vf_ctl <= 1'b0;
    end else begin
        overrun <= 1'b0;
        vb_we <= 1'b0; kb_we <= 1'b0;
        if (line_start) begin
            // the line now shown, if visible, should be built: not still building, not skipped
            overrun <= vf != VF_IDLE ||
                       (vpos_vis && ((kf != KF_IDLE && b_line == vpos) || bl == vpos));
            // the Voodoo row: line - yoffs, a stride of bytes a line, of the buffer in front now: the
            // game swaps at once (swapbufferCMD 0), and the buffer behind is cleared and drawn into
            // from the swap on. A swap inside the picture shows from the next line, as in MAME
            v_shown <= v_base;
            if (next_line == v_yoffs) v_rowoff <= (il && fld) ? {9'h0, v_stride, 1'b0} : 26'd0;
            else v_rowoff <= v_rowoff + (il ? {8'h0, v_stride, 2'b00} : {9'h0, v_stride, 1'b0});
            if (pan_row) pan_a <= pan_a + 25'(PAN_W / 4);
            if (next_line == v_yoffs) pan_y <= 7'd0;
            else if (pan_y != 7'd127) pan_y <= pan_y + 7'd1;
            pan_l[next_line[0]] <= 1'b0;
            // a row still arriving from an overrun is let finish (its data is in flight)
            if (next_vis && vf == VF_IDLE) begin
                vf <= (next_line >= v_yoffs && v_live) ? VF_ADDR : VF_ZERO;
                vf_w <= 9'd0; vf_bank <= next_line[0];
            end else if (next_line == 10'd0 && vf == VF_IDLE) begin
                s_addr <= PAN_CTL; s_burst <= 11'd2; vf_ctl <= 1'b1;
                vf <= VF_REQ;
            end
        end
        // (in a line's first clock too: a row still under way must not lose a beat, or it never ends)
        case (vf)
            VF_ZERO: begin
                vb_we <= 1'b1; vb_wa <= {vf_bank, vf_w[8:1]}; vb_wd <= 64'h0;
                vf_w <= vf_w + 9'd2;
                if (vf_w[8:1] == row_last) vf <= pan_row ? VF_PAN : VF_IDLE;
            end
            VF_ADDR: begin
                s_addr <= FB_BASE + {2'b00, 26'(v_shown + v_rowoff) & ~26'd3}; vf_pan <= 1'b0;
                s_burst <= row_beats > 8'd128 ? 11'd256 : {2'b00, row_beats, 1'b0};
                vf_last <= row_beats > 8'd128 ? 8'd127 : row_last;
                vf <= VF_REQ;
            end
            VF_PAN: begin
                s_addr <= {pan_a, 3'b000}; s_burst <= 11'(PAN_W / 2); vf_pan <= 1'b1;
                vf_w <= 9'(PAN_X / 2); vf_last <= 8'((PAN_X + PAN_W) / 4 - 1);
                vf <= VF_REQ;
            end
            VF_MORE: begin                      // the row's second burst
                s_addr <= s_addr + 28'd1024; s_burst <= {2'b00, row_beats - 8'd128, 1'b0};
                vf_last <= row_last;
                vf <= VF_REQ;
            end
            VF_REQ: if (s_waitn) vf <= VF_DATA;
            VF_DATA: if (s_rvalid && vf_ctl) begin
                pan_on <= s_rdata[0]; pan_a <= s_rdata[27:3];
                vf_ctl <= 1'b0; vf <= VF_IDLE;
            end else if (s_rvalid) begin
                vb_we <= 1'b1; vb_wa <= {vf_bank, vf_w[8:1]}; vb_wd <= {s_rdata_hi, s_rdata};
                vf_w <= vf_w + 9'd2;
                if (vf_w[8:1] == vf_last) begin
                    if (vf_pan) pan_l[vf_bank] <= 1'b1;
                    vf <= vf_pan ? VF_IDLE : vf_last != row_last ? VF_MORE : pan_row ? VF_PAN : VF_IDLE;
                end
            end
            default: ;
        endcase

        // ------------------------------------------------ K037122 rows, ahead of the display
        if (xi_n != 10'd0) begin
            row_cx <= row_cx + incxx;
            row_cy <= row_cy + incxy;
            xi_n <= xi_n - 10'd1;
        end else if (yi_n != 10'd0) begin
            row_cx <= row_cx + incyx;
            row_cy <= row_cy + incyy;
            yi_n <= yi_n - 10'd1;
        end
        if (kp_we) begin
            kb_we <= 1'b1; kb_wa <= {b_bank, kp_x}; kb_wd <= kp_pal ? {1'b1, k_rdata[15:0]} : 17'h0;
        end
        kp_we <= 1'b0;
        case (kf)
        KF_IDLE:
            // take line bl when it is 1-3 lines ahead of the one shown (its bank is free); a line
            // the display has reached or passed is skipped. Then step to the next line.
            if (fp_take) begin
                fp_have <= 1'b1; fp_incy <= k_incy; fp_incx <= k_incx; fp_map128 <= k_ctl[16]; fp_ctl2_2 <= k_ctl2[2];
                row_cx <= startx; row_cy <= starty; xi_n <= k_xoffs; yi_n <= k_yoffs + 10'(il && fld);
                bl <= v_yoffs;
            end else if (run && xi_n == 10'd0 && yi_n == 10'd0 && (bl >= v_yoffs ? bl_ahead || bl_late : fp_have)) begin
                if (bl_ahead && bl_vis) begin
                    b_line <= bl; b_bank <= bl[1:0];
                    cx <= row_cx; cy <= row_cy;
                    kf_x <= 10'd0; kf_thave <= 1'b0; kf_rhave <= 1'b0;
                    kf <= KF_RUN;
                end
                if ({2'b0, bl} + 12'd1 >= vtotal) begin
                    bl <= 10'd0; fp_have <= 1'b0;
                end else begin
                    bl <= bl + 10'd1; yi_n <= il ? 10'd2 : 10'd1;
                end
            end
        KF_RUN:
            if (kf_x == v_width) kf <= KF_END;
            else if (inmap && !k_thit) begin
                kf_tidx <= ti;                  // tile word read this clock (k_raddr)
                kf <= KF_TILE;
            end else if (inmap && !k_rhit) begin
                kf_rwa <= rwa;
                kf <= KF_CHAR;
            end else begin
                // a pixel: transparent outside the map or at pen 0, else its palette word,
                // read this clock (k_raddr) and written the next
                kp_we <= 1'b1; kp_x <= kf_x; kp_pal <= inmap && cpen != 8'h0;
                kf_x <= kf_x + 10'd1;
                cx <= cx + incxx; cy <= cy + incxy;
            end
        KF_TILE: begin
            kf_tile <= k_rdata; kf_thave <= 1'b1;
            kf <= KF_RUN;
        end
        KF_CHAR: if (c_ack) begin
            kf_row <= c_rdata; kf_rhave <= 1'b1;
            kf <= KF_RUN;
        end
        KF_END: kf <= KF_IDLE;                  // the last pixel's write
        default: ;
        endcase
    end
end

// ------------------------------------------------------------------------------------------
// Was each line there when it was first shown? What is finished is kept by the bank it is in: the line's number and the
// clock. Not checked: from a change of the raster to the second frame after it, as the lines ahead were built for the old one.
// ------------------------------------------------------------------------------------------

wire         k_done = kf == KF_END;
wire         vz_done = vf == VF_ZERO && vf_w[8:1] == row_last;
wire         vd_last = vf == VF_DATA && s_rvalid && !vf_ctl && vf_w[8:1] == vf_last;
wire         v_done = vz_done || (vd_last && !vf_pan && vf_last == row_last);
wire         p_done = vd_last && vf_pan;
logic [13:0] now;
logic [3:0]  k_ok;
logic [9:0]  k_ln [4];
logic [13:0] k_at [4];
logic [1:0]  v_ok, p_due;
logic [9:0]  v_ln [2];                  // the line each bank's row is for
logic [13:0] v_at [2];
logic [42:0] geom;
logic [1:0]  settle;
logic        c1, c1_k, c1_v, c1_p;
logic [13:0] c1_ka, c1_va;
always_ff @(posedge clk) begin
    now  <= now + 14'd1;
    geom <= {il, v_yoffs, v_height, v_width, il ? 12'd0 : vtotal};
    // what is shown, a clock after its line began
    c1   <= line_start && vpos_vis && settle == 2'd0;
    if (line_start) begin
        late_line <= vpos;
        c1_k  <= k_ok[vpos[1:0]] && k_ln[vpos[1:0]] == vpos;
        c1_v  <= v_ok[vpos[0]] && v_ln[vpos[0]] == vpos;
        c1_p  <= !p_due[vpos[0]];
        c1_ka <= now - k_at[vpos[1:0]];
        c1_va <= now - v_at[vpos[0]];
        k_ok[vpos[1:0]] <= 1'b0; v_ok[vpos[0]] <= 1'b0;
        p_due[vpos[0]] <= 1'b0;
        if (next_vis && vf == VF_IDLE) begin v_ln[next_line[0]] <= next_line; v_ok[next_line[0]] <= 1'b0; end
        if (vpos == 10'd0 && settle != 2'd0) settle <= settle - 2'd1;
    end
    checked <= line_start && vpos == 10'd0 && settle <= 2'd1;
    // finished (after the check: a line that ends as it begins to be shown is late)
    if (k_done) begin k_ok[b_bank] <= 1'b1; k_ln[b_bank] <= b_line; k_at[b_bank] <= now; end
    if (v_done) begin v_ok[vf_bank] <= 1'b1; p_due[vf_bank] <= pan_row; end
    if (p_done) p_due[vf_bank] <= 1'b0;
    if (v_done || p_done) v_at[vf_bank] <= now;
    late    <= c1 ? {c1_v && !c1_p, !c1_v, !c1_k} : 3'd0;
    ready   <= c1;
    ready_k <= c1_k ? c1_ka : 14'd0;
    ready_v <= c1_v && c1_p ? c1_va : 14'd0;
    if (geom != {il, v_yoffs, v_height, v_width, il ? 12'd0 : vtotal}) settle <= 2'd2;
    if (reset) begin
        now <= 14'd0; k_ok <= 4'd0; v_ok <= 2'd0; p_due <= 2'd0; settle <= 2'd2; c1 <= 1'b0;
        late <= 3'd0; ready <= 1'b0; checked <= 1'b0;
    end
end

// ------------------------------------------------------------------------------------------
// Output
// ------------------------------------------------------------------------------------------

wire [9:0] hpos = hpix;
wire       hvis = hpos >= v_xoffs && hpos < v_xoffs + v_width;
wire       vis  = hvis && vpos >= v_yoffs && vpos < v_yoffs + v_height;
wire [9:0] ox   = hpos - v_xoffs;

logic        pan_x;                     // with kb_q: a pixel under the panel's columns
always_ff @(posedge clk) pan_x <= ox[9:2] >= 8'(PAN_X / 4) && ox[9:2] < 8'((PAN_X + PAN_W) / 4);
logic [23:0] kb_q24;
hornet_sdpram #(.AW(9), .DW(64)) u_vbuf (.clk,
    .a_addr(vb_wa), .a_be({8{vb_we}}), .a_wdata(vb_wd),
    .b_addr({vpos[0], ox[9:2]}), .b_rdata(vb_q));
wire [31:0] vb_w  = ox[1] ? vb_q[63:32] : vb_q[31:0];
wire [15:0] vb_px = ox[0] ? vb_w[31:16] : vb_w[15:0];
hornet_dpram #(.AW(11), .DW(24)) u_kbuf (.clk,
    .a_addr({kb_wa[11:10], kb_wa[8:0]}), .a_be({3{kb_we && !kb_wa[9]}}), .a_wdata({7'h0, kb_wd}), .a_rdata(),
    .b_addr({vpos[1:0], ox[8:0]}), .b_be(3'b000), .b_wdata(24'h0), .b_rdata(kb_q24));
// the columns from 512 on, in a block of their own: 128 x 4 banks
logic [17:0] kx_q;
logic        kx_sel;
hornet_sdpram #(.AW(9), .DW(18), .BW(9)) u_kxbuf (.clk,
    .a_addr({kb_wa[11:10], kb_wa[6:0]}), .a_be({2{kb_we && kb_wa[9]}}), .a_wdata({1'b0, kb_wd}),
    .b_addr({vpos[1:0], ox[6:0]}), .b_rdata(kx_q));
always_ff @(posedge clk) kx_sel <= ox[9];
assign kb_q = kx_sel ? kx_q[16:0] : kb_q24[16:0];

// The border covers the picture's own outermost 16 pixels, with 4 black ones inside it, so that nothing bright in the game touches it. 8 lines at
// the top, where the scores are. A field has half as many lines
localparam logic [9:0] BW = 10'd16;
logic [9:0] bt, bb, bk, wx0, wx1, wy0, wy1, kx0, kx1, ky0, ky1;
logic       b_white, b_black;
always_ff @(posedge clk) begin
    bb  <= il ? BW >> 1 : BW;
    bt  <= il ? 10'd4 : 10'd8;
    bk  <= il ? 10'd2 : 10'd4;
    wx0 <= v_xoffs + BW;  wx1 <= v_xoffs + v_width - BW;
    wy0 <= v_yoffs + bt;  wy1 <= v_yoffs + v_height - bb;
    kx0 <= wx0 + 10'd4;   kx1 <= wx1 - 10'd4;
    ky0 <= wy0 + bk;      ky1 <= wy1 - bk;
    b_white <= border && (hpos < wx0 || hpos >= wx1 || vpos < wy0 || vpos >= wy1);
    b_black <= border && (hpos < kx0 || hpos >= kx1 || vpos < ky0 || vpos >= ky1);
end

always_ff @(posedge clk) begin
    vid_ce <= pph == 3'd1;
    if (pph == 3'd1) begin
        vid_de <= vis;
        vid_hb <= !hvis;
        vid_vb <= !(vpos >= v_yoffs && vpos < v_yoffs + v_height);
        vid_hs <= hpos >= hs_start;
        vid_vs <= vs_now;
        vid_x <= ox;
        vid_y <= vpos - v_yoffs;
        if (b_white || b_black) {vid_r, vid_g, vid_b} <= {24{b_white}};
        else if (kb_q[16] && !(pan_x && pan_l[vpos[0]])) begin
            // K037122 palette word: blue 15-11, red 10-6, green 5-0 (pal5bit / pal6bit)
            vid_r <= {kb_q[10:6], kb_q[10:8]};
            vid_g <= {kb_q[5:0], kb_q[5:4]};
            vid_b <= {kb_q[15:11], kb_q[15:13]};
        end else begin
            vid_r <= rtab[vb_px[15:11]];
            vid_g <= gtab[vb_px[10:5]];
            vid_b <= btab[vb_px[4:0]];
        end
    end
end

endmodule
