// SPDX-License-Identifier: GPL-3.0-or-later
//
// The scanout's picture into DDR3, for the framework's HDMI output, which shows a finished picture out of memory
// (framework/vid_fetch.sv), and for the analog output's scanout. Four buffers: one on each output, one finished, one being
// written.
//
//   a line      its pixels, 3 bytes each (R, G, B), 16 of them in 3 words of 16 bytes, go into one half of a line
//               memory; the line's end hands that half to the memory port's side, which writes it as one burst
//   interlaced  (f1 is 1 in the field of the odd lines) field line n is, with weave, row 2n or 2n + 1, and the buffer
//               changes after the odd field. Without (bob) a field is a picture: rows 2n and 2n + 1, the odd field's a
//               row lower, 2n + 1 and 2n + 2, and its first line row 0 as well
//   finished    at the vertical sync the buffer's header is written, and once that is in memory the buffer is the
//               one to show. The next one to write is neither that nor the one either output has taken (`taken`, `a_buf`).
//               The first buffer comes before the others, so that MiSTer's screenshots are of a late picture
//
// A buffer: the header in the first 16 of 2,048 bytes, then a row every 2,048. MiSTer's main program takes its
// screenshots from the first buffer, by this header (its scaler.cpp): 01 01, then in 16 bits, high byte first, the
// header's size, 0, width, height, bytes a row, and the size the picture has on HDMI.
//
// Every burst is begun only with all its data at hand, so a reset of the video leaves none open; the port's own
// reset (mrst) is behind the framework's mem_guard, which ends the burst.

module pic_writer #(
    parameter logic [31:0] BASE = 32'h2000_0000         // four buffers of 2 MB
) (
    input  logic         clk,
    input  logic         rst,            // power-up
    input  logic         vrst,           // the video starts again: what there is of a picture is dropped
    input  logic         ce,             // a pixel
    input  logic         de, vs, f1,
    input  logic [23:0]  rgb,            // R, G, B
    input  logic         weave,
    input  logic [11:0]  out_w, out_h,   // the picture's size on HDMI
    input  logic [1:0]   taken,          // the buffer the output has taken
    input  logic         vbl,            // the output's vertical blank: it takes a picture within 16 clocks of its start
    output logic [31:0]  fb_base,        // row 0 of the picture to show
    output logic [11:0]  fb_w, fb_h,
    output logic         shown,          // the output has taken one
    output logic         fresh,          // pulse: a picture is finished
    output logic         late,           // pulse: a line came while the one before was still being written: it is lost
    input  logic         a_use,          // the scanout is shown; else it holds no buffer, and `a_take` is 0
    input  logic         a_take,         // pulse: the scanout takes the picture finished last
    output logic [1:0]   a_buf,
    output logic [11:0]  a_w, a_h,
    output logic         a_have,

    input  logic         mclk,
    input  logic         mrst,
    output logic         m_req,          // a burst is ready; it goes when the port is given
    input  logic         m_gnt,
    output logic         m_we,
    output logic [27:0]  m_addr,
    output logic [7:0]   m_bcnt,
    output logic [127:0] m_din,
    input  logic         m_busy,
    output logic         m_last          // the burst's last beat is taken
);

// ---- the pixels into words ----
localparam int MAX_W = 672;             // 126 words
logic [143:0] sh;                       // six pixels, the latest highest
logic [3:0]   i;                        // the next pixel of a group of 16
logic [11:0]  px, ln, wd;               // pixels of the line, lines of the field, the widest line
logic         on, vs_q;                 // a line is under way
logic         w_go, w_we, bank;
logic [1:0]   w_sel;
logic [6:0]   wa;
logic [127:0] w_d;
wire          take = de && px < 12'(MAX_W);
wire          push = take || (!de && i != 4'd0);        // the group's rest is filled up behind the line

// ---- the field, the buffers ----
logic         f_il, f_f1, f_wv;         // of the field under way: interlaced, of the odd lines, both fields in one
logic         f1_last;
logic         known;                    // the field before is known, so whether this one is interlaced is too
logic         even;                     // the field before was the even one of a weave
logic [1:0]   buf_w;                    // the buffer being written
logic         h_pend, h_busy;           // the header is due, is being written
logic         have;                     // there is a finished picture
logic [2:0]   vb_s;
logic [4:0]   vb_n;                     // clocks since the output's blank began
logic [1:0]   nx;                       // the next buffer is due
logic [11:0]  p_w, p_h;

// ---- the job for the port's side: it stands from j_t's change until the next, a line later ----
logic         j_t, j_hdr, j_bank;
logic [1:0]   j_buf, j_n;               // rows to write, 1 to 3
logic [9:0]   j_row;                    // the first; row 0 of the picture is 1
logic [7:0]   j_beats;
logic [127:0] j_head;
logic         d_t;                      // done: equal to j_t
logic [2:0]   d_s;
wire          idle = d_s[2] == j_t;

wire  [9:0]   n10 = ln[9:0];
wire  [9:0]   r0  = !f_il ? n10 + 10'd1 : f_f1 && (f_wv || ln != 12'd0) ? {n10[8:0], 1'b0} + 10'd2 : {n10[8:0], 1'b0} + 10'd1;
wire  [1:0]   rn  = !f_il || f_wv ? 2'd1 : f_f1 && ln == 12'd0 ? 2'd3 : 2'd2;
wire          eol = on && !de && i == 4'd0;

function automatic logic [15:0] be(input logic [15:0] v); return {v[7:0], v[15:8]}; endfunction
function automatic logic [1:0] other(input logic [1:0] a, b, c);    // none of the three, of 0 to 3
    for (int k = 0; k < 3; k++) if (a != 2'(k) && b != 2'(k) && c != 2'(k)) return 2'(k);
    return 2'd3;
endfunction

always_ff @(posedge clk) begin
    w_go <= 1'b0;
    late <= ce && eol && !idle && ln < 12'd500 && !rst && !vrst;
    if (ce) begin
        vs_q <= vs;
        if (push) begin
            sh <= {rgb[7:0], rgb[15:8], rgb[23:16], sh[143:24]};
            i  <= i + 4'd1;
            w_go  <= i == 4'd5 || i == 4'd10 || i == 4'd15;
            w_sel <= i[3:2];                            // 5: 1, 10: 2, 15: 3
        end
        if (take) begin
            px <= px + 12'd1;
            on <= 1'b1;
            if (!on && ln == 12'd0) begin               // the field's first pixel
                f_il <= f1 || f1_last;
                f_f1 <= f1;
                f_wv <= weave;
            end
        end
        if (eol) begin
            on <= 1'b0;
            px <= 12'd0;
            if (px > wd) wd <= px;
            ln <= ln + 12'd1;
            bank <= !bank;
            if (idle && ln < 12'd500) begin
                j_t <= !j_t; j_hdr <= 1'b0; j_bank <= bank; j_buf <= buf_w;
                j_row <= r0; j_n <= rn; j_beats <= {1'b0, wa};
            end
        end
        if (vs && !vs_q) begin
            if (ln != 12'd0) begin
                f1_last <= f_f1;
                known   <= 1'b1;
                even    <= known && f_il && f_wv && !f_f1;
                if (known && (!f_il || !f_wv || (f_f1 && even))) begin
                    h_pend <= 1'b1;
                    p_w <= wd;
                    p_h <= f_il ? {ln[10:0], 1'b0} : ln;
                end
            end
            ln <= 12'd0; wd <= 12'd0;
        end
    end
    // the words, one and two clocks behind their last pixel
    w_we <= w_go;
    w_d  <= w_sel == 2'd1 ? sh[127:0] : w_sel == 2'd2 ? sh[135:8] : sh[143:16];
    if (w_we) wa <= wa + 7'd1;
    if (ce && !on && !w_go && !w_we) wa <= 7'd0;

    // the header, then the buffer is the one to show
    d_s <= {d_s[1:0], d_t};
    if (h_pend && idle && !h_busy && !(ce && eol)) begin
        h_pend <= 1'b0; h_busy <= 1'b1;
        j_t <= !j_t; j_hdr <= 1'b1; j_buf <= buf_w; j_row <= 10'd0; j_n <= 2'd1; j_beats <= 8'd1;
        j_head <= {be({4'd0, out_h}), be({4'd0, out_w}), be(16'd2048), be({4'd0, p_h}), be({4'd0, p_w}), 16'd0, be(16'd2048), 16'h0101};
    end else if (h_busy && idle) begin
        h_busy  <= 1'b0;
        fb_base <= BASE + {9'd0, buf_w, 21'd2048};
        fb_w    <= p_w;
        fb_h    <= p_h;
        have    <= 1'b1;
        nx      <= 2'b01;
    end
    // the next buffer, once `taken` shows what the output took in the clock fb_base changed
    if (nx != 2'd0) nx <= {nx[0], 1'b0};
    if (nx[1]) buf_w <= other(buf_w, taken, a_use ? a_buf : taken);
    fresh <= nx[0];
    if (a_take && have) begin a_buf <= fb_base[22:21]; a_w <= fb_w; a_h <= fb_h; a_have <= 1'b1; end

    vb_s <= {vb_s[1:0], vbl};
    if (vb_s[1] && !vb_s[2]) vb_n <= have ? 5'd1 : 5'd0;
    else if (vb_n != 5'd0) vb_n <= vb_n + 5'd1;
    if (vb_n == 5'd31) shown <= 1'b1;

    if (rst || vrst) begin
        i <= 4'd0; px <= 12'd0; ln <= 12'd0; wd <= 12'd0; on <= 1'b0; f1_last <= 1'b0; known <= 1'b0; even <= 1'b0; vs_q <= 1'b1;
        w_go <= 1'b0; w_we <= 1'b0; wa <= 7'd0; h_pend <= 1'b0;
    end
    if (rst) begin
        j_t <= 1'b0; bank <= 1'b0; buf_w <= 2'd0; h_busy <= 1'b0; shown <= 1'b0; have <= 1'b0; vb_n <= 5'd0; nx <= 2'd0;
        a_buf <= 2'd0; a_w <= 12'd512; a_h <= 12'd384; a_have <= 1'b0; fresh <= 1'b0;
        fb_base <= BASE + 32'd2048; fb_w <= 12'd512; fb_h <= 12'd384;
    end
end

// ---- the port's side ----
logic [2:0]   j_s;
logic         run, hdr;
logic [1:0]   n;
logic [9:0]   row;
logic [7:0]   beats, left;
logic [6:0]   ra;
logic         v0, v1, v2;               // the word is asked for, in the memory's address register, in its output register
logic [127:0] q;
wire          en = !v2 || (m_gnt && !m_busy);
dc_ram #(.AW(8), .DW(128)) u_line (.wclk(clk), .we(w_we), .wa({bank, wa}), .wd(w_d),
    .rclk(mclk), .rce(en), .ra({j_bank, ra}), .q);

assign m_req  = v2;
assign m_we   = v2 && m_gnt;
assign m_addr = {BASE[31:21] + {9'd0, j_buf}, row, 7'd0};
assign m_bcnt = beats;
assign m_din  = hdr ? j_head : q;
assign m_last = m_we && !m_busy && left == 8'd1;

always_ff @(posedge mclk) begin
    j_s <= {j_s[1:0], j_t};
    if (!run) begin
        if (j_s[2] != d_t) begin
            run <= 1'b1; hdr <= j_hdr; n <= j_n; row <= j_row; beats <= j_beats; left <= j_beats;
            ra <= 7'd0; v0 <= 1'b1;
        end
    end else begin
        if (en) begin
            v1 <= v0; v2 <= v1;
            if (v0) begin
                ra <= ra + 7'd1;
                if ({1'b0, ra} + 8'd1 == beats) v0 <= 1'b0;
            end
        end
        if (m_we && !m_busy) left <= left - 8'd1;
        if (m_last) begin
            if (n == 2'd1) begin run <= 1'b0; d_t <= j_s[2]; end
            else begin n <= n - 2'd1; row <= row + 10'd1; left <= beats; ra <= 7'd0; v0 <= 1'b1; end
        end
    end
    if (mrst) begin run <= 1'b0; v0 <= 1'b0; v1 <= 1'b0; v2 <= 1'b0; d_t <= j_s[2]; end
end

endmodule

// The memory port between the output's reader, the scanout's and the writer: a write burst goes between two reads'
// commands, whole. The words read go to whoever asked: the port gives them in the commands' order.
module pic_port (
    input  logic         clk,
    input  logic         rst,
    input  logic         r_rd,
    input  logic [27:0]  r_addr,
    input  logic [7:0]   r_bcnt,
    output logic         r_busy,
    output logic         r_dr,
    input  logic         s_rd,
    input  logic [27:0]  s_addr,
    input  logic [7:0]   s_bcnt,
    output logic         s_busy,
    output logic         s_dr,
    input  logic         w_req,
    output logic         w_gnt,
    input  logic         w_we,
    input  logic [27:0]  w_addr,
    input  logic [7:0]   w_bcnt,
    output logic         w_busy,
    input  logic         w_last,
    output logic         p_rd, p_we,
    output logic [27:0]  p_addr,
    output logic [7:0]   p_bcnt,
    input  logic         p_busy,
    input  logic         p_dr
);
// the reads under way: whose, how many words
logic [8:0] q [8];
logic [2:0] qw, qr;
logic [3:0] qn;
logic [7:0] left;
logic       own, v;
logic       s_gnt;                      // the scanout's command is on the port
wire        full = qn == 4'd8;
wire        rd   = s_gnt ? s_rd : r_rd;
assign p_rd   = rd && !w_gnt && !full;
assign p_we   = w_we;
assign p_addr = w_gnt ? w_addr : s_gnt ? s_addr : r_addr;
assign p_bcnt = w_gnt ? w_bcnt : s_gnt ? s_bcnt : r_bcnt;
assign r_busy = p_busy || w_gnt || s_gnt || full;
assign s_busy = p_busy || w_gnt || !s_gnt || full;
assign w_busy = p_busy;
assign r_dr   = p_dr && !own;
assign s_dr   = p_dr && own;
wire   go   = p_rd && !p_busy;
wire   pop  = (qn != 4'd0) && (!v || (p_dr && left == 8'd1));
always_ff @(posedge clk) begin
    if (w_last) w_gnt <= 1'b0;
    else if (w_req && !w_gnt && !r_rd && !s_gnt) w_gnt <= 1'b1;
    // between two commands of the others
    else if (s_rd && !s_gnt && !w_gnt && !r_rd) s_gnt <= 1'b1;
    if (s_gnt && go) s_gnt <= 1'b0;
    if (go) begin q[qw] <= {s_gnt, p_bcnt}; qw <= qw + 3'd1; end
    if (p_dr) begin left <= left - 8'd1; if (left == 8'd1) v <= 1'b0; end
    if (pop) begin {own, left} <= q[qr]; qr <= qr + 3'd1; v <= 1'b1; end
    qn <= qn + 4'(go) - 4'(pop);
    if (rst) begin w_gnt <= 1'b0; s_gnt <= 1'b0; qw <= 3'd0; qr <= 3'd0; qn <= 4'd0; v <= 1'b0; end
end
endmodule
