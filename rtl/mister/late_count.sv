// SPDX-License-Identifier: GPL-3.0-or-later
//
// The lines that were not there when they were due, each kind counted on its own, since the board's last reset (a load, the OSD's or
// the HPS's reset, a new session): the control block's 0x8020 to 0x8037 (docs/HOST_PORT.md). The counts stop at 65,535.

module late_count (
    input  logic         clk,
    input  logic         clr,
    input  logic [2:0]   late,           // hornet_video's: the K037122's line, the Voodoo's row, the panel's
    input  logic [9:0]   late_line,
    input  logic         f1,
    input  logic         ready, checked,
    input  logic [13:0]  ready_k, ready_v,
    input  logic         w_late,         // the picture writer's
    input  logic         h_late,         // the HDMI output's: a change, on any clock
    input  logic         a_late,         // the analog scanout's
    output logic [191:0] w
);
logic [15:0] n [6];
logic [5:0]  ev;
logic [2:0]  h_s;
logic [15:0] frames;
logic [9:0]  at;
logic        at_f1;
logic [15:0] min_k, min_v;
always_ff @(posedge clk) begin
    h_s <= {h_s[1:0], h_late};
    ev  <= {a_late, h_s[2] != h_s[1], w_late, late};
    for (int i = 0; i < 6; i++) if (ev[i] && n[i] != 16'hFFFF) n[i] <= n[i] + 16'd1;
    if (late[0]) begin at <= late_line; at_f1 <= f1; end
    if (checked) frames <= frames + 16'd1;
    if (ready && {2'd0, ready_k} < min_k) min_k <= {2'd0, ready_k};
    if (ready && {2'd0, ready_v} < min_v) min_v <= {2'd0, ready_v};
    if (clr) begin
        for (int i = 0; i < 6; i++) n[i] <= 16'd0;
        ev <= 6'd0; frames <= 16'd0; at <= 10'd0; at_f1 <= 1'b0; min_k <= 16'hFFFF; min_v <= 16'hFFFF;
    end
end
assign w = {32'd0, min_v, min_k, 5'd0, at_f1, at, frames, n[5], n[4], n[3], n[2], n[1], n[0]};
endmodule
