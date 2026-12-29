// SPDX-License-Identifier: GPL-3.0-or-later
//
// The menu text MiSTer's main program reads (command 0x14), in a memory a program on the ARM can write: Pinedra's
// "a program's own OSD lines" (Pinedra GPU's doc/CORE.md section 6, interface level 22). Main reads the text
// again each time it draws the core's menu, so its own menu shows the program's lines.
//
//   0-95      the core's alone: HEAD, whose last item is a separator without its end ("-"), filled with
//             dots to 95. The write port cannot reach it (arm_host's address starts at 96)
//   96-1023   TAIL, and what a program puts over it, a 0 after the last
//
// It sits on hps_io's EXT_BUS and answers that one command in hps_io's place, with hps_io's timing: a
// character a strobe after the command's, registered.

module osd_conf #(
    parameter HEAD = "Core;;-",
    parameter TAIL = "V,v1;",
    parameter int HLEN = $size(HEAD) >> 3,
    parameter int TLEN = $size(TAIL) >> 3
) (
    input  logic        clk,            // hps_io's clk_sys
    input  logic        io_enable,      // EXT_BUS[34]
    input  logic        io_strobe,      // EXT_BUS[33]
    input  logic [15:0] io_din,         // EXT_BUS[31:16]
    output logic        sel,            // EXT_BUS[32]
    output logic [15:0] dout,           // EXT_BUS[15:0]
    input  logic        we,
    input  logic [9:0]  wa,
    input  logic [7:0]  wd
);

(* ramstyle = "M10K, no_rw_check" *) logic [7:0] mem [1024];
initial begin
    for (int i = 0; i < 1024; i++)
        mem[i] = i < HLEN ? HEAD[(HLEN - 1 - i) * 8 +: 8] : i < 95 ? "." : i == 95 ? ";" :
                 i - 96 < TLEN ? TAIL[(TLEN - 1 - (i - 96)) * 8 +: 8] : 8'd0;
end

logic [7:0]  q;
logic [10:0] n;                         // the character the next strobe takes; past the memory: 0
logic        cmd_in;                    // the command's own strobe is over
always_ff @(posedge clk) begin
    if (we) mem[wa] <= wd;
    q <= mem[n[9:0]];
end
always_ff @(posedge clk) begin
    if (!io_enable) begin sel <= 1'b0; cmd_in <= 1'b0; dout <= 16'd0; n <= 11'd0; end
    else if (io_strobe) begin
        cmd_in <= 1'b1;
        if (!cmd_in) sel <= io_din == 16'h0014;
        else if (sel) begin
            dout <= n[10] ? 16'd0 : {8'd0, q};
            if (!n[10]) n <= n + 11'd1;
        end
    end
end

endmodule
