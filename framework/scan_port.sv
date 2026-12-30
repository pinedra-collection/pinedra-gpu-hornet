// SPDX-License-Identifier: GPL-3.0-or-later
//
// scan_port.sv - The scanout's reads out of the stored pictures. The scanout asks for words of two pixels of 4 bytes, a
// line every 4,096 bytes and a picture every 2 MB from 0; pic_writer's pictures have 3 bytes a pixel, 2,048 a line. A
// burst of 64 words, 128 pixels, is 24 beats of 16 bytes here. One burst at a time.
//
//   the address in words   [19:18] the buffer, [17:9] the line, [8:6] the burst in it, [5:0] 0

module scan_port #(
    parameter logic [31:0] BASE = 32'h2000_0000
) (
    input  logic         clk,
    input  logic         rst,            // power-up, and with mrst
    input  logic         s_rd,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [28:0]  s_addr,
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic [7:0]   s_bcnt,
    output logic         s_busy,
    output logic [63:0]  s_dout,
    output logic         s_dout_ready,
    output logic         idle,           // nothing is owed

    input  logic         mclk,
    input  logic         mrst,
    output logic         m_rd,
    output logic [27:0]  m_addr,
    output logic [7:0]   m_bcnt,
    input  logic         m_busy,
    input  logic [127:0] m_dout,
    input  logic         m_dout_ready
);
logic         q_t = 1'b0;               // changes with each burst asked for
logic         d_t;                      // equal to it once the burst is in the memory
logic [1:0]   buf_q;
logic [8:0]   row;
logic [2:0]   blk;
logic [6:0]   n;                        // words
logic [2:0]   d_s, q_s;
logic         act_m;                    // the port's side: a burst is under way
logic [4:0]   wa, wa1;
logic         w1;                       // a beat, a clock later: straight from the HPS it came too early for the memory (hold)
logic [127:0] d1;

logic         act, go;
logic [6:0]   left;
logic [4:0]   ra;
logic [1:0]   nb;                       // of three beats, the next
logic [2:0]   k;                        // of the eight words in them, the next
logic [127:0] mq, b0;
logic [383:0] sh;
logic         full;
assign idle   = !act && d_s[2] == q_t;
assign s_busy = !idle;

lut_ram #(.AW(5), .DW(128)) u_mem (.wclk(mclk), .we(w1), .wa(wa1), .wd(d1), .ra, .q(mq));

always_ff @(posedge clk) begin
    d_s <= {d_s[1:0], d_t};
    s_dout_ready <= 1'b0;
    b0 <= mq;
    if (!act) begin
        go <= 1'b0; full <= 1'b0; ra <= 5'd0; nb <= 2'd0;
        if (s_rd && idle) begin
            act <= 1'b1; q_t <= !q_t;
            {buf_q, row, blk} <= s_addr[19:6]; n <= s_bcnt[6:0]; left <= s_bcnt[6:0];
        end
    end else if (!go) begin
        if (d_s[2] == q_t) begin go <= 1'b1; ra <= 5'd1; end
    end else begin
        // three beats, then the words in them
        if (!full) begin
            sh <= {b0, sh[383:128]};
            nb <= nb + 2'd1;
            if (nb == 2'd2) begin nb <= 2'd0; full <= 1'b1; k <= 3'd0; end
            else ra <= ra + 5'd1;
        end else begin
            // (R, G, B in memory; the scanout takes B, G, R, x)
            s_dout <= {8'd0, sh[31:24], sh[39:32], sh[47:40], 8'd0, sh[7:0], sh[15:8], sh[23:16]};
            s_dout_ready <= 1'b1;
            sh <= {48'd0, sh[383:48]};
            k <= k + 3'd1; left <= left - 7'd1;
            if (k == 3'd7) begin full <= 1'b0; ra <= ra + 5'd1; end
            if (left == 7'd1) act <= 1'b0;
        end
    end
    if (rst) begin act <= 1'b0; s_dout_ready <= 1'b0; end
end

// ---- the port's side ----
logic [7:0]   owed;
always_ff @(posedge mclk) begin
    q_s <= {q_s[1:0], q_t};
    w1 <= m_dout_ready && act_m; wa1 <= wa; d1 <= m_dout;
    if (!act_m) begin
        if (q_s[2] != d_t) begin
            act_m <= 1'b1; m_rd <= 1'b1; wa <= 5'd0;
            m_addr <= {BASE[31:21] + {9'd0, buf_q}, {1'b0, row} + 10'd1, {1'b0, blk, 3'b000} + {blk, 4'b0000}};
            m_bcnt <= 8'((10'({n, 1'b0}) + 10'(n) + 10'd7) >> 3);
            owed   <= 8'((10'({n, 1'b0}) + 10'(n) + 10'd7) >> 3);
        end
    end else begin
        if (!m_busy) m_rd <= 1'b0;
        if (m_dout_ready) begin
            wa <= wa + 5'd1; owed <= owed - 8'd1;
            if (owed == 8'd1) begin act_m <= 1'b0; d_t <= q_s[2]; end
        end
    end
    if (mrst) begin act_m <= 1'b0; m_rd <= 1'b0; d_t <= q_s[2]; end
end
endmodule
