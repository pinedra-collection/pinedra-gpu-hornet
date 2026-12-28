// SPDX-License-Identifier: GPL-3.0-or-later
//
// hornet_dpram with a clock a port (the shared RAM: the PPC's side on clk_sys, the SHARC's on its
// own clock). Simultaneous accesses to one word from the two sides read undefined data, as the
// M10K's mixed-port read-during-write.
//
// Each byte is a RAM of its own with its own write enable. An M10K with byte enables holds 1K x 8;
// a byte without them, as 5 bits in 2K x 5 blocks and 3 in 8K x 1, takes 28 blocks for 32K, not 32.

module hornet_dpram2 #(
    parameter int AW = 15,
    parameter int DW = 32               // a multiple of 8
) (
    input  logic            clk_a,      // port A's clock
    input  logic            clk_b,      // port B's clock
    input  logic [AW-1:0]   a_addr,
    input  logic [DW/8-1:0] a_be,       // bytes written this clock
    input  logic [DW-1:0]   a_wdata,
    output logic [DW-1:0]   a_rdata,
    input  logic [AW-1:0]   b_addr,
    input  logic [DW/8-1:0] b_be,
    input  logic [DW-1:0]   b_wdata,
    output logic [DW-1:0]   b_rdata
);

genvar k;
generate for (k = 0; k < DW / 8; k++) begin : g_lane
    hornet_wdpram2 #(.AW(AW), .DW(5), .MAXD(2048)) u_lo (.clk_a, .clk_b,
        .a_addr, .a_we(a_be[k]), .a_wdata(a_wdata[8*k +: 5]), .a_rdata(a_rdata[8*k +: 5]),
        .b_addr, .b_we(b_be[k]), .b_wdata(b_wdata[8*k +: 5]), .b_rdata(b_rdata[8*k +: 5]));
    hornet_wdpram2 #(.AW(AW), .DW(3), .MAXD(8192)) u_hi (.clk_a, .clk_b,
        .a_addr, .a_we(a_be[k]), .a_wdata(a_wdata[8*k+5 +: 3]), .a_rdata(a_rdata[8*k+5 +: 3]),
        .b_addr, .b_we(b_be[k]), .b_wdata(b_wdata[8*k+5 +: 3]), .b_rdata(b_rdata[8*k+5 +: 3]));
end endgenerate

endmodule

// whole words of any width, a clock a port
module hornet_wdpram2 #(
    parameter int AW = 15,
    parameter int DW = 5,
    parameter int MAXD = 0              // the block depth to slice by (altsyncram maximum_depth), 0: any
) (
    input  logic          clk_a, clk_b,
    input  logic [AW-1:0] a_addr,
    input  logic          a_we,
    input  logic [DW-1:0] a_wdata,
    output logic [DW-1:0] a_rdata,
    input  logic [AW-1:0] b_addr,
    input  logic          b_we,
    input  logic [DW-1:0] b_wdata,
    output logic [DW-1:0] b_rdata
);

`ifndef ALTERA_RESERVED_QIS
    logic [DW-1:0] mem [1 << AW];

    always_ff @(posedge clk_a) begin
        if (a_we) mem[a_addr] <= a_wdata;
        a_rdata <= mem[a_addr];
    end
    always_ff @(posedge clk_b) begin
        if (b_we) mem[b_addr] <= b_wdata;
        b_rdata <= mem[b_addr];
    end
`else
    altsyncram #(
        .operation_mode("BIDIR_DUAL_PORT"),
        .ram_block_type("M10K"),
        .intended_device_family("Cyclone V"),
        .lpm_type("altsyncram"),
        .numwords_a(1 << AW), .widthad_a(AW), .width_a(DW),
        .numwords_b(1 << AW), .widthad_b(AW), .width_b(DW),
        .width_byteena_a(1), .width_byteena_b(1),
        .maximum_depth(MAXD),
        .outdata_reg_a("UNREGISTERED"), .outdata_reg_b("UNREGISTERED"),
        .address_reg_b("CLOCK1"), .indata_reg_b("CLOCK1"), .wrcontrol_wraddress_reg_b("CLOCK1"),
        .byteena_reg_b("CLOCK1"),
        .clock_enable_input_a("BYPASS"), .clock_enable_output_a("BYPASS"),
        .clock_enable_input_b("BYPASS"), .clock_enable_output_b("BYPASS"),
        .outdata_aclr_a("NONE"), .outdata_aclr_b("NONE"),
        .read_during_write_mode_mixed_ports("DONT_CARE"),
        .read_during_write_mode_port_a("NEW_DATA_NO_NBE_READ"),
        .read_during_write_mode_port_b("NEW_DATA_NO_NBE_READ"),
        .power_up_uninitialized("FALSE")
    ) u_ram (
        .clock0(clk_a), .clock1(clk_b),
        .address_a(a_addr), .data_a(a_wdata), .wren_a(a_we), .byteena_a(1'b1), .q_a(a_rdata),
        .address_b(b_addr), .data_b(b_wdata), .wren_b(b_we), .byteena_b(1'b1), .q_b(b_rdata),
        .aclr0(1'b0), .aclr1(1'b0), .addressstall_a(1'b0), .addressstall_b(1'b0),
        .clocken0(1'b1), .clocken1(1'b1), .clocken2(1'b1), .clocken3(1'b1),
        .rden_a(1'b1), .rden_b(1'b1), .eccstatus()
    );
`endif

endmodule
