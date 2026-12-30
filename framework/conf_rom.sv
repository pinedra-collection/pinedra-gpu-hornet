// SPDX-License-Identifier: GPL-3.0-or-later
//
// conf_rom.sv - The menu text's memory, in place of Pinedra GPU's file of the same name (framework/README.md):
// the text from parameters instead of a file, the ports and the two clocks from address to data as there.
//
//   0-95      the core's alone: HEAD, whose last item is a separator without its end ("-"), filled with
//             dots to 95. The write port cannot reach it
//   96-1023   TAIL, and what a program puts over it, a 0 after the last

module conf_rom #(
    parameter HEAD = "Core;;-",
    parameter TAIL = "V,v1;",
    parameter int HLEN = $size(HEAD) >> 3,
    parameter int TLEN = $size(TAIL) >> 3
) (
    input  logic       clk,
    input  logic [9:0] addr,
    output logic [7:0] q,
    input  logic       we,
    input  logic [9:0] wa,
    input  logic [7:0] wd
);
(* ramstyle = "M10K, no_rw_check" *) logic [7:0] mem [1024];
initial begin
    for (int i = 0; i < 1024; i++)
        mem[i] = i < HLEN ? HEAD[(HLEN - 1 - i) * 8 +: 8] : i < 95 ? "." : i == 95 ? ";" :
                 i - 96 < TLEN ? TAIL[(TLEN - 1 - (i - 96)) * 8 +: 8] : 8'd0;
end
logic [7:0] m;
always_ff @(posedge clk) begin
    if (we && wa >= 10'd96) mem[wa] <= wd;
    m <= mem[addr];
    q <= m;
end
endmodule
