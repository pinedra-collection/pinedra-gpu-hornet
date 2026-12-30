// vid_fetch.sv - Reads the framebuffer's lines for the HDMI output
// Changed for this core (framework/README.md).
// (doc/FRAMEWORK_INTERFACE.md sections 9.3 and 24, "Reading the memory")
//
// The output (vid_scale.sv) names the line it will need at the top of the output line after
// the one being shown: `want`, with a toggle of `wt`. This keeps that line and the ones after
// it in the line memories, and reads those that are not there yet, the wanted one first,
// through the video memory port in bursts of BURST beats of 16 bytes (the GPU and the ARM use
// the memory heavily, and a line read in short bursts comes too late: 2 KB a burst is what the
// existing output needed at 1280 and 1920 pixels a line). The output is told nothing back: a
// line that is late is shown as far as it has come.
//
// There are five line memories (section 24.4: four lines at once down the frame, and one
// being read). `want` counts lines from two above the framebuffer's first: line number n is
// framebuffer line n - 2, kept within 0 and h - 1, so that the edges' lines stand where the
// four taps reach beyond the framebuffer (n from 0 to h + 3). Line n is in memory n mod 5; the
// wanted line and the three after it are kept; a line more than four beyond the one wanted
// before would land in a memory still being shown, and is left alone.
//
// A frame begins with a toggle of `fl`: the framebuffer's address, bytes a row and size are
// taken (they are steady then, vid_geom.sv) and no line counts as being there.
//
// The memory holds pixels of three bytes, red first; a row begins at a beat. Three beats are
// sixteen pixels, two words of a line memory: word w holds pixels 8 w to 8 w + 7, the first
// lowest, each {R, G, B}. `lb_off` stays 0.
//
// The clock is the memory port's (the HPS's 100 MHz). `rst` is the port's user reset: the
// stage in front (mem_guard.sv) ends what was under way.

(* altera_attribute = "-name AUTO_ROM_RECOGNITION OFF" *)
module vid_fetch #(
    parameter int BURST = 128
) (
    input  logic         clk,
    input  logic         rst,

    input  logic [31:0]  f_base,                     // any clock, steady when fl toggles
    input  logic [13:0]  f_stride,
    input  logic [11:0]  f_w, f_h,
    input  logic         fl,
    input  logic [10:0]  want,                       // any clock, steady when wt toggles
    input  logic         wt,
    input  logic [10:0]  sn,                         // a line begins to be shown (vid_scale.sv): any clock, steady
    input  logic [1:0]   sk,                         // when st toggles
    input  logic         st_go,
    output logic         late,                       // changes when one of its lines is not there

    output logic         m_rd,
    output logic [27:0]  m_addr,
    output logic [7:0]   m_bcnt,
    input  logic         m_busy,
    input  logic [127:0] m_dout,
    input  logic         m_dout_ready,

    output logic [4:0]   lb_we,                      // the line memories' write side
    output logic [7:0]   lb_wa,
    output logic [191:0] lb_wd,
    output logic [9:0]   lb_off                      // their rows' offsets
);
    typedef enum logic [2:0] { S_IDLE, S_SCAN, S_MUL, S_CMD, S_DATA, S_LAST } st_t;
    st_t         st;
    logic [2:0]  fl_s, wt_s;
    logic        fl_pend, wt_pend;
    logic        live;                               // a frame's values and a first wanted line are there

    logic [31:0] base;
    logic [13:0] stride;
    logic [11:0] w, h1, h2;                          // the width; the height less 1, plus 2
    logic [12:0] h4;                                 // the line numbers there are: the height plus 4
    logic [10:0] cur, prev;
    logic [2:0]  cur5;                               // cur mod 5
    logic [10:0] held [5];
    logic [4:0]  held_ok;

    logic [1:0]  k;                                  // which of the lines kept
    logic [10:0] line;                               // the one being read (its number)
    logic [2:0]  slot;                               // and its memory
    logic [10:0] mul_l;
    logic [31:0] acc;
    logic [24:0] sh;
    logic [9:0]  left;                               // beats still to ask for
    logic [9:0]  beats, got;                         // of the line; that have come

    // x mod 5 for an 11-bit x: 16 is 1 mod 5, so the sum of its three nibbles is x mod 5; its
    // remainder (0 to 37) from a table of six bits (written out as one: Quartus makes a
    // divider of `%`)
    function automatic logic [2:0] mod5(input logic [10:0] x);
        logic [5:0] s;
        logic [2:0] t [64];
        for (int i = 0; i < 64; i++) t[i] = 3'(i % 5);
        s = {2'd0, x[3:0]} + {2'd0, x[7:4]} + {3'd0, x[10:8]};      // 0 to 37
        mod5 = t[s];
    endfunction

    wire  [11:0] cand  = {1'b0, cur} + {10'd0, k};
    wire  [11:0] ahead = cand - {1'b0, prev};
    wire  [2:0]  c5s   = cur5 + {1'b0, k};
    wire  [2:0]  c5    = (c5s >= 3'd5) ? c5s - 3'd5 : c5s;
    wire         there = held_ok[c5] && held[c5] == cand[10:0];
    wire         need  = {1'b0, cand} < h4 && ahead <= 12'd4 && !there;
    wire         last_k = k == 2'd3;
    // the framebuffer's row of line `cand`: ring5's numbers stand two above it, kept within it
    /* verilator lint_off UNUSEDSIGNAL */
    wire  [11:0] row   = (cand[11:1] == 11'd0) ? 12'd0 : (cand >= h2) ? h1 : cand - 12'd2;
    /* verilator lint_on UNUSEDSIGNAL */
    /* verilator lint_off UNUSEDSIGNAL */
    wire  [12:0] span  = {1'b0, w} + 13'd15;                          // in sixteens, three beats each
    /* verilator lint_on UNUSEDSIGNAL */
    wire  [10:0] nb    = {1'b0, span[12:4], 1'b0} + {2'd0, span[12:4]};
    wire  [7:0]  bc    = (left > 10'(BURST)) ? 8'(BURST) : left[7:0];

    logic [2:0]   st_s, c_s;
    logic         c_go, c_bad;
    logic [10:0]  c_n;
    logic [1:0]   c_k;
    wire          c_miss = c_bad || ({2'd0, c_n} < h4 && !(held_ok[c_s] && held[c_s] == c_n));

    logic [1:0]   ph;                                // which of three beats comes
    logic [127:0] kept;                              // what the word under way has of the beats before
    logic [191:0] raw;
    logic [7:0]   wn;
    always_comb                                      // red and blue change places
        for (int i = 0; i < 8; i++) lb_wd[i*24 +: 24] = {raw[i*24 +: 8], raw[i*24 + 8 +: 8], raw[i*24 + 16 +: 8]};

    always_ff @(posedge clk) begin
        fl_s <= {fl_s[1:0], fl};
        wt_s <= {wt_s[1:0], wt};
        if (fl_s[2] != fl_s[1]) fl_pend <= 1'b1;
        if (wt_s[2] != wt_s[1]) wt_pend <= 1'b1;
        lb_we <= 5'd0;

        // the lines a line on the screen is made from, one a clock: a count for each such line that lacks one
        st_s <= {st_s[1:0], st_go};
        if (st_s[2] != st_s[1]) begin
            c_go <= 1'b1; c_n <= sn; c_k <= sk; c_s <= mod5(sn); c_bad <= 1'b0;
        end else if (c_go) begin
            c_n <= c_n + 11'd1; c_k <= c_k - 2'd1; c_s <= (c_s == 3'd4) ? 3'd0 : c_s + 3'd1;
            c_bad <= c_miss;
            if (c_k == 2'd0) begin c_go <= 1'b0; if (c_miss) late <= ~late; end
        end

        case (st)
        S_IDLE: begin
            if (fl_pend) begin                       // a frame's values first
                fl_pend <= 1'b0;
                base <= f_base; stride <= f_stride; w <= f_w;
                h1 <= f_h - 12'd1; h2 <= f_h + 12'd2; h4 <= {1'b0, f_h} + 13'd4;
                held_ok <= 5'd0;
                live <= 1'b0;
            end else if (wt_pend) begin
                wt_pend <= 1'b0;
                cur  <= want;
                cur5 <= mod5(want);
                prev <= live ? cur : want;
                live <= 1'b1;
                k    <= 2'd0;
                st   <= S_SCAN;
            end
        end
        S_SCAN: begin
            if (fl_pend || wt_pend)
                st <= S_IDLE;                        // something newer
            else if (need) begin
                line  <= cand[10:0];
                slot  <= c5;
                mul_l <= row[10:0];
                acc   <= base;
                sh    <= {11'd0, stride};
                held_ok[c5] <= 1'b0;
                st    <= S_MUL;
            end else if (last_k)
                st <= S_IDLE;
            else
                k <= k + 2'd1;
        end
        S_MUL: begin                                 // the row's address: base + row * bytes a row
            if (mul_l[0]) acc <= acc + {7'd0, sh};
            sh    <= {sh[23:0], 1'b0};
            mul_l <= {1'b0, mul_l[10:1]};
            if (mul_l == 11'd0) begin
                m_addr <= acc[31:4];
                lb_off <= 10'd0;
                ph     <= 2'd0;
                wn     <= 8'd0;
                beats  <= (nb > 11'd512) ? 10'd512 : nb[9:0];
                left   <= (nb > 11'd512) ? 10'd512 : nb[9:0];
                got    <= 10'd0;
                st     <= S_CMD;
            end
        end
        S_CMD, S_DATA: begin
            if (st == S_CMD) begin
                if (!m_rd) begin
                    m_rd   <= 1'b1;
                    m_bcnt <= bc;
                end else if (!m_busy) begin
                    m_rd   <= 1'b0;
                    m_addr <= m_addr + {20'd0, m_bcnt};
                    left   <= left - {2'd0, m_bcnt};
                    if (left == {2'd0, m_bcnt}) st <= S_DATA;
                end
            end
            if (m_dout_ready) begin
                got  <= got + 10'd1;
                ph   <= (ph == 2'd2) ? 2'd0 : ph + 2'd1;
                kept <= (ph == 2'd1) ? {64'd0, m_dout[127:64]} : m_dout;
                if (ph != 2'd0) begin
                    lb_we[slot] <= 1'b1;
                    lb_wa <= wn;
                    raw   <= (ph == 2'd1) ? {m_dout[63:0], kept} : {m_dout, kept[63:0]};
                    wn    <= wn + 8'd1;
                end
                if (got + 10'd1 == beats) st <= S_LAST;
            end
        end
        S_LAST: begin                                // the line is there
            held[slot] <= line;
            held_ok[slot] <= !fl_pend;               // a line of the frame before is not one of this
            st <= S_SCAN;
        end
        default: st <= S_IDLE;
        endcase

        if (rst) begin
            st <= S_IDLE;
            m_rd <= 1'b0;
            fl_pend <= 1'b0; wt_pend <= 1'b0;
            live <= 1'b0;
            held_ok <= 5'd0;
            lb_we <= 5'd0;
            c_go <= 1'b0;
        end
    end
endmodule
