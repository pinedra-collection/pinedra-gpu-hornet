// SPDX-License-Identifier: GPL-3.0-or-later
//
// sync_move.sv - The analog picture's position on the game's own raster (Pinedra GPU's doc/CORE.md section 7, "Position"): the
// syncs move against the picture, `hpos` steps of 160 ns (2 pixels of 12.5 MHz) and `vpos` lines, right and down positive.
//
// The raster is not this block's, so its syncs are foretold. A line sync comes a line's length after the last one, less
// the steps. The field sync and the field's name go, twice a line at the moved line sync and half a line after it, into a
// memory; they are read back as long ago as two fields' length (which ends where it began, interlaced or not), less the
// lines. Both lengths are measured.
//
// What comes too near a sync is black with data enable low, as in scanout.sv: the line sync and 1.9 us after it, the field
// sync and 8 lines after it. With both at 0 the raster goes through as it is.

module sync_move (
    input  logic       clk,
    input  logic       rst,
    input  logic [4:0] hpos, vpos,       // two's complement
    input  logic       i_hs, i_vs, i_f1, i_de,
    output logic       o_hs, o_vs, o_f1, o_de
);
logic        hq, vq;
logic [12:0] t, len, wid;                // clocks since the line sync's beginning; between two; its own length
logic [12:0] at;                         // where in the line the moved one begins
logic        hs, hs_q;
logic [12:0] ht, near;                   // clocks since the moved one's beginning; left until the picture may show
logic [10:0] wp, rp;                     // places in the memory, two a line
logic [10:0] fa, fb, fn;                 // of the last field, the one before, since the last field sync
logic [1:0]  mq;
logic        tick, tick2, tick3;
logic [3:0]  vn;
wire  signed [12:0] dx = 13'($signed(hpos)) * 13'sd10;
wire  signed [10:0] dy = {{5{vpos[4]}}, vpos, 1'b0};
wire         on = hpos != 5'd0 || vpos != 5'd0;
(* ramstyle = "M10K, no_rw_check" *) logic [1:0] mem [2048];

always_ff @(posedge clk) begin
    hq <= i_hs; vq <= i_vs;
    if (i_hs && !hq) begin len <= t; t <= 13'd1; end
    else if (t != '1) t <= t + 13'd1;
    if (!i_hs && hq) wid <= t;
    at <= hpos == 5'd0 ? 13'd1 : dx > 0 ? len - dx + 13'd1 : 13'd1 - dx;

    // the moved line sync
    tick <= 1'b0;
    if (t == at) begin hs <= 1'b1; ht <= 13'd0; tick <= 1'b1; end
    else begin
        if (ht != '1) ht <= ht + 13'd1;
        if (ht + 13'd1 == wid) hs <= 1'b0;
        if (ht + 13'd1 == {1'b0, len[12:1]}) tick <= 1'b1;
    end
    hs_q <= hs;
    if (hs) near <= 13'd122;
    else if (near != 13'd0) near <= near - 13'd1;

    // the field sync
    if (tick) begin mem[wp] <= {i_f1, i_vs}; wp <= wp + 11'd1; fn <= fn + 11'd1; end
    if (i_vs && !vq) begin fa <= fn + 11'(tick); fb <= fa; fn <= 11'd0; end
    rp <= wp - 11'd1 - (fa + fb) + 11'(dy);
    mq <= mem[rp];
    tick2 <= tick; tick3 <= tick2;
end
logic tick4;
always_ff @(posedge clk) begin
    tick4 <= tick3;
    if (tick4) begin
        if (mq[0]) vn <= 4'd8;
        else if (vn != 4'd0 && hs) vn <= vn - 4'd1;
    end
    if (on) begin
        o_hs <= hs;
        if (tick4) begin o_vs <= mq[0]; o_f1 <= mq[1]; end
        o_de <= i_de && !hs && near == 13'd0 && !o_vs && !(tick4 && mq[0]) && vn == 4'd0;
    end else begin
        o_hs <= i_hs; o_vs <= i_vs; o_f1 <= i_f1; o_de <= i_de;
    end
    if (rst) begin o_vs <= 1'b0; o_hs <= 1'b0; o_de <= 1'b0; vn <= 4'd0; end
end
endmodule
