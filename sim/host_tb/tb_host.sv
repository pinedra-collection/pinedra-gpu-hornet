// SPDX-License-Identifier: GPL-3.0-or-later
//
// arm_host with the memory it has in the core: hornet_ddr3 (a second master reading bursts all the
// time stands for the Voodoo), and hornet_cgload into hornet_sdram with the chip model. The DDR3
// port, the board and the ARM are sim/host_tb/main.cpp's.

module tb_host #(parameter int POLL = 1024) (
    input  logic        clk, rst, restart,
    output logic        brd_rst,
    input  logic        traffic,
    output logic        hw_valid,
    input  logic        hw_ready,       // the board's (targets 0-4)
    output logic        hw_take,        // a write taken, whatever its target
    output logic [2:0]  hw_sel,
    output logic [21:0] hw_addr,
    output logic [3:0]  hw_be,
    output logic [31:0] hw_wdata,
    output logic        hr_valid,
    input  logic        hr_ready,
    output logic [13:0] hr_addr,
    input  logic        hr_rvalid,
    input  logic [31:0] hr_rdata,
    input  logic [31:0] st_comm,
    input  logic [15:0] st_dsp_wr, st_swaps,
    input  logic        vblank,
    input  logic [31:0] fb_shown,
    input  logic [10:0] ps2_key,
    input  logic [31:0] joy0, joy1,
    input  logic [15:0] joy0_l, joy1_l,
    input  logic [63:0] status,
    output logic [15:0] osd_hide,
    output logic        weave, ar_held, ar_full,
    input  logic        io_enable, io_strobe,   // HPS_BUS, Main's side
    input  logic [15:0] io_din,
    output logic [15:0] io_dout,
    output logic        opt_set,
    output logic [15:0] opt_new,
    input  logic        DDRAM_BUSY,
    output logic [7:0]  DDRAM_BURSTCNT,
    output logic [28:0] DDRAM_ADDR,
    input  logic [63:0] DDRAM_DOUT,
    input  logic        DDRAM_DOUT_READY,
    output logic        DDRAM_RD,
    output logic [63:0] DDRAM_DIN,
    output logic [7:0]  DDRAM_BE,
    output logic        DDRAM_WE
);

wire [2:0]       m_read, m_write, m_waitn, m_rvalid;
wire [2:0][31:0] m_addr, m_wdata, m_wdata_hi;
wire [2:0][10:0] m_burst;
wire [2:0][3:0]  m_be, m_be_hi;
wire [31:0]      m_rdata, m_rdata_hi;
wire             idle, cg_ready;
// the reset reaches the port and the memories a clock after brd_rst, as in KonamiHornet.sv
logic            board_reset;
always_ff @(posedge clk) board_reset <= brd_rst || rst;
wire             hw_cg = hw_sel == 3'd5;
wire             host_ready = hw_cg ? cg_ready : hw_ready;
assign hw_take = hw_valid && host_ready;

arm_host #(.POLL(POLL)) dut (
    .clk, .rst, .restart, .brd_rst, .brd_idle(idle),
    .m_read(m_read[1]), .m_write(m_write[1]), .m_addr(m_addr[1]), .m_burst(m_burst[1]), .m_be(m_be[1]),
    .m_be_hi(m_be_hi[1]), .m_wdata(m_wdata[1]), .m_wdata_hi(m_wdata_hi[1]), .m_waitn(m_waitn[1]),
    .m_rvalid(m_rvalid[1]), .m_rdata, .m_rdata_hi,
    .hw_valid, .hw_ready(host_ready), .hw_sel, .hw_addr, .hw_be, .hw_wdata,
    .hr_valid, .hr_ready, .hr_addr, .hr_rvalid, .hr_rdata,
    .st_comm, .st_dsp_wr, .st_swaps, .vblank, .fb_shown,
    .ps2_key, .ps2_mouse(25'd0), .ps2_mouse_ext(16'd0), .joy0, .joy1, .joy0_l, .joy0_r(16'd0), .joy1_l, .status,
    .osd_hide, .weave, .str_we, .str_wa, .str_wd, .ar_held, .ar_full, .opt_set, .opt_new
);

// the menu text behind the framework's own hps_io
wire        str_we;
wire [9:0]  str_wa;
wire [7:0]  str_wd;
wire [35:0] ext_bus;
wire [45:0] HPS_BUS;
assign HPS_BUS[31:16] = io_din;
assign HPS_BUS[35:33] = {1'b0, io_enable, io_strobe};
assign HPS_BUS[45:38] = 8'd0;
assign io_dout = HPS_BUS[15:0];
osd_conf #(.HEAD({"Test;;", "-;", "R[63],Quit;", "h0H1-"}), .TAIL({"O[25],Own,A,B;", "V,v1;"})) conf (
    .clk, .io_enable(ext_bus[34]), .io_strobe(ext_bus[33]), .io_din(ext_bus[31:16]),
    .sel(ext_bus[32]), .dout(ext_bus[15:0]), .we(str_we), .wa(str_wa), .wd(str_wd));
hps_io #(.CONF_STR("Test;;")) hps (.clk_sys(clk), .HPS_BUS, .EXT_BUS(ext_bus), .status_menumask(osd_hide),
    .status_in(128'd0), .status_set(1'b0), .ioctl_wait(1'b0));

// the other masters: 64-beat reads, one after the other
logic [11:0] ta;
always_ff @(posedge clk) if (rst) ta <= '0; else if (m_waitn[0]) ta <= ta + 12'd1;
assign m_read[0] = traffic && !board_reset; assign m_addr[0] = 32'h3F40_0000 + {11'd0, ta, 9'd0};
assign m_burst[0] = 11'd128;
assign {m_read[2], m_write[2], m_write[0]} = '0;
assign {m_addr[2], m_burst[2]} = '0;
assign {m_be[2], m_be[0], m_be_hi[2], m_be_hi[0]} = '0;
assign {m_wdata[2], m_wdata[0], m_wdata_hi[2], m_wdata_hi[0]} = '0;
hornet_ddr3 #(.N(3), .WIDE(3'b111), .PRI(-1)) ddr3 (
    .clk, .reset(rst), .drain(board_reset), .idle,
    .m_read, .m_write, .m_addr, .m_burst, .m_be, .m_wdata, .m_waitn, .m_rvalid, .m_rready(3'b111), .m_rdata,
    .m_be_hi, .m_wdata_hi, .m_rdata_hi,
    .DDRAM_BUSY, .DDRAM_BURSTCNT, .DDRAM_ADDR, .DDRAM_DOUT, .DDRAM_DOUT_READY, .DDRAM_RD,
    .DDRAM_DIN, .DDRAM_BE, .DDRAM_WE, .dbg(), .dbg_cmd(), .dbg_ret()
);

wire        d_we, d_ready;
wire [25:0] d_addr;
wire [15:0] d_din;
hornet_cgload cgload (.clk, .reset(rst), .valid(hw_valid && hw_cg), .ready(cg_ready), .addr(hw_addr), .data(hw_wdata),
    .d_we, .d_addr, .d_din, .d_ready);
wire [15:0] SDRAM_DQ;
wire [12:0] SDRAM_A;
wire [1:0]  SDRAM_BA;
wire        SDRAM_nCS, SDRAM_nWE, SDRAM_nRAS, SDRAM_nCAS, SDRAM_CLK;
hornet_sdram sdram (.clk, .clk_mem(clk), .init(rst), .reset(rst), .flush(board_reset),
    .SDRAM_A, .SDRAM_DQ, .SDRAM_DQML(), .SDRAM_DQMH(), .SDRAM_BA, .SDRAM_nCS, .SDRAM_nWE, .SDRAM_nRAS, .SDRAM_nCAS,
    .SDRAM_CLK, .SDRAM_CKE(),
    .a_req(1'b0), .a_addr(19'd0), .a_be(4'd0), .a_wdata(32'd0), .a_ack(),
    .b_req(1'b0), .b_we(1'b0), .b_addr(23'd0), .b_wdata(32'd0), .b_left(3'd0), .b_ack(), .b_rdata(),
    .c_req(1'b0), .c_addr(19'd0), .c_ack(), .c_rdata(),
    .d_we, .d_addr, .d_din, .d_ready);
sdram_chip_model_128 chip (.clk(SDRAM_CLK), .SDRAM_DQ, .SDRAM_A, .SDRAM_BA, .SDRAM_nCS, .SDRAM_nWE, .SDRAM_nRAS, .SDRAM_nCAS);

endmodule
