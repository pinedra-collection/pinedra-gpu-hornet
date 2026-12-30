// hornet_top.sv - The DE10-Nano's FPGA: Konami Hornet's CG board in Pinedra's framework
// (framework/README.md; made from Pinedra GPU's fpga/own/pinedra_top.sv, whose sections are cited)
//
// The PPC403 side runs on the ARM and reaches the board through DDR3: rtl/mister/arm_host.sv reads its command
// ring and drives the board's host port (docs/HOST_PORT.md). No .mra: the ARM copies the CG ROM to SDRAM through the
// ring (target 5, hornet_cgload), and builds the game's input bytes from the input ring and the option word.
//
// Clocks:
//   clk        64 MHz (PLL from CLK2): the board, its picture (vid_ce), the analog path, the word bus and both command
//              parts, SDRAM and DDR3 port 1; SDRAM's own clock is the same at 270 degrees
//   clk_dsp    51.2 MHz from the same PLL, the SHARC's (asynchronous to clk in the SDC; the board crosses it)
//   clk_hdmi   the HDMI pixel clock (the reconfigurable PLL from CLK1): the scaler, its overlay
//   clk_user   the HPS's 100 MHz, memory port 0: the picture's writer, the output's reader and the scanout's
//   clk_aud    24.576 MHz (PLL from CLK3): sound, on memory port 2
//   clk1_50    the PLL Reconfig block; clk2_50: buttons, the expander, the reset button
//   clk_hout   the HDMI pins' clock: clk_hdmi, or clk for direct video
//   clk_vga    the analog pixel clock for boards that want one
//
// Resets: ports 0 and 2 are cut off by the reset wish (the first 20 ms, the HPS in reset, main's request, the
// button), each by a mem_guard, which ends what is under way first. Port 1's guard takes the first 20 ms, the HPS's
// reset and the button, and starts everything on clk again (sys_reset). Main's request alone, the OSD's reset and
// the user button end the program's session (`restart`): the board is reset once hornet_ddr3 has drained.

module hornet_top #(
    parameter int         START     = 2_000_000      // clocks of the HPS's the reset wish lasts after the FPGA is loaded
) (
    input  logic        clk1_50, clk2_50, clk3_50,

    output logic        hdmi_clk, hdmi_de, hdmi_hs, hdmi_vs,
    output logic [23:0] hdmi_d,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic        hdmi_int,
    /* verilator lint_on UNUSEDSIGNAL */
    inout  wire         hdmi_scl, hdmi_sda,
    output logic        hdmi_i2s, hdmi_lrclk, hdmi_bclk, hdmi_mclk,

    output wire  [5:0]  vga_r, vga_g, vga_b,
    output wire         vga_hs, vga_vs,
    input  logic        io_en_n,                     // an I/O board is there (low)

    output wire         aud_l, aud_r, aud_spdif,

    output wire         led_user, led_disk, led_power,       // the I/O board's
    input  logic        btn_user_n, btn_osd_n, btn_reset_n,

    output wire  [3:0]  sd2_dat,                     // the second SD card's pins
    output wire         sd2_cmd, sd2_clk,

    output wire         alt_cs, alt_clk, alt_mosi,   // the "alternative" SD pins
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic        alt_miso,
    /* verilator lint_on UNUSEDSIGNAL */
    inout  wire         alt_cd_spdif,                // card detect, or S/PDIF with an expander
    output wire         io_scl,                      // the expander's I2C
    inout  wire         io_sda,

    output wire  [6:0]  user_io,
    output wire         adc_convst, adc_sck, adc_sdi,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic        adc_sdo,
    input  logic [1:0]  sw_lo,                       // switches 0 and 1
    /* verilator lint_on UNUSEDSIGNAL */

    input  logic [1:0]  key_n,
    input  logic [3:2]  sw,
    output logic [7:0]  led,

    output logic [12:0] sdram_a,
    output logic [1:0]  sdram_ba,
    inout  wire  [15:0] sdram_dq,
    output logic        sdram_dqml, sdram_dqmh, sdram_clk, sdram_cke, sdram_we_n, sdram_cas_n, sdram_cs_n, sdram_ras_n
);
    // ================================================================ clocks
    logic clk, clk_dsp, pll_ok;
    core_pll_u u_pll (.refclk(clk2_50), .rst(1'b0), .outclk_0(clk), .outclk_1(sdram_clk), .outclk_2(clk_dsp),
        .locked(pll_ok));

    logic        clk_hdmi, hdmi_ok, m_write, m_wait, m_reset;
    logic [5:0]  m_addr;
    logic [31:0] m_data;
    logic [63:0] to_pll, from_pll;
    hdmi_pll_u u_hpll (.refclk(clk1_50), .rst(m_reset), .outclk_0(clk_hdmi), .locked(hdmi_ok),
        .reconfig_to_pll(to_pll), .reconfig_from_pll(from_pll));
    pll_cfg u_pcfg (.mgmt_clk_clk(clk1_50), .mgmt_reset_reset(m_reset),
        .mgmt_avalon_slave_waitrequest(m_wait), .mgmt_avalon_slave_read(1'b0), .mgmt_avalon_slave_write(m_write),
        .mgmt_avalon_slave_readdata(), .mgmt_avalon_slave_address(m_addr), .mgmt_avalon_slave_writedata(m_data),
        .reconfig_from_pll_reconfig_from_pll(from_pll), .reconfig_to_pll_reconfig_to_pll(to_pll));

    logic clk_aud, aud_ok;
    audio_pll_u u_apll (.refclk(clk3_50), .rst(1'b0), .outclk_0(clk_aud), .locked(aud_ok));

    logic clk_user;

    // the core's PLL not locked: the link and the command parts wait
    logic [2:0] rst_s;
    always_ff @(posedge clk or negedge pll_ok)
        if (!pll_ok) rst_s <= 3'b111;
        else         rst_s <= {rst_s[1:0], 1'b0};
    wire rst = rst_s[2];                             // the link and the command parts keep main's settings through every other reset

    logic [3:0] mr = 4'd0;                           // the first clocks of CLK1
    always_ff @(posedge clk1_50) if (mr != 4'd15) mr <= mr + 4'd1;
    wire mrst = mr != 4'd15;

    // ================================================================ the HPS
    logic        h2f_rst_n, cold_rst_n;
    logic [31:0] gp_in, gp_out;
    logic        p0_rd, p0_we, p0_busy, p0_dout_ready;
    logic [27:0] p0_addr;
    logic [7:0]  p0_bcnt;
    logic [127:0] p0_dout, p0_din;
    logic [15:0] p0_be;
    logic        p1_rd, p1_we, p1_busy, p1_dout_ready;
    logic [28:0] p1_addr;
    logic [7:0]  p1_bcnt, p1_be;
    logic [63:0] p1_din, p1_dout;
    logic        p2_rd, p2_busy, p2_dout_ready;
    logic [7:0]  p2_bcnt;
    logic [28:0] p2_addr;
    logic [63:0] p2_dout;
    logic        spi_clk, spi_mosi, spi_ss_n, spi_miso;
    logic        i2c_scl_low, i2c_sda_low;
    logic        h_vs, vid_vs;

    assign hdmi_scl = i2c_scl_low ? 1'b0 : 1'bz;
    assign hdmi_sda = i2c_sda_low ? 1'b0 : 1'bz;

    hps_ports u_hps (
        .user_clk(clk_user), .h2f_rst_n, .cold_rst_n, .gp_in, .gp_out,
        .m0_clk(clk_user), .m0_rd(p0_rd), .m0_we(p0_we), .m0_din(p0_din), .m0_be(p0_be), .m0_addr(p0_addr), .m0_bcnt(p0_bcnt), .m0_busy(p0_busy),
        .m0_dout(p0_dout), .m0_dout_ready(p0_dout_ready),
        .m1_clk(clk), .m1_rd(p1_rd), .m1_we(p1_we), .m1_addr(p1_addr), .m1_bcnt(p1_bcnt), .m1_din(p1_din),
        .m1_be(p1_be), .m1_busy(p1_busy), .m1_dout(p1_dout), .m1_dout_ready(p1_dout_ready),
        .m2_clk(clk_aud),
        .m2_rd(p2_rd), .m2_addr(p2_addr), .m2_bcnt(p2_bcnt), .m2_busy(p2_busy), .m2_dout(p2_dout),
        .m2_dout_ready(p2_dout_ready),
        .irq({vid_vs, h_vs}),
        .spi_clk, .spi_mosi, .spi_ss_n, .spi_miso,
        .i2c_scl_low, .i2c_sda_low, .i2c_scl(hdmi_scl), .i2c_sda(hdmi_sda));

    // ================================================================ resets
    // the first 20 ms of the HPS's clock
    logic [20:0] start_n = 21'd0;
    logic        starting = 1'b1;
    always_ff @(posedge clk_user) begin
        if (start_n != 21'(START)) start_n <= start_n + 21'd1;
        starting <= start_n != 21'(START);
    end

    logic rst_req, btn_core_rst;
    wire  wish = starting | ~h2f_rst_n | rst_req | btn_core_rst;     // (of four clocks: taken in below)
    logic [2:0] stop0_s, stop1_s, stop2_s, arst_s;
    always_ff @(posedge clk_user) stop0_s <= {stop0_s[1:0], wish};
    always_ff @(posedge clk)      stop1_s <= {stop1_s[1:0], starting | ~h2f_rst_n | btn_core_rst};
    always_ff @(posedge clk_aud)  stop2_s <= {stop2_s[1:0], wish};
    always_ff @(posedge clk_aud)  arst_s  <= {arst_s[1:0], ~aud_ok};

    // ================================================================ the word bus and the commands
    logic        stb, sel_file, sel_ctl, sel_osd_hdmi, sel_osd_analog, ctl_stb, ctl_end, hold, led_req;
    logic [15:0] word, ctl_cmd, ans_sys, ans_core;
    logic [10:0] ctl_idx;
    logic        btn_osd, btn_user, io_dig;
    logic [2:0]  bo_s, bu_s, bd_s, hr_s;
    always_ff @(posedge clk) begin
        bo_s <= {bo_s[1:0], btn_osd};
        bu_s <= {bu_s[1:0], btn_user};
        bd_s <= {bd_s[1:0], io_dig};
        hr_s <= {hr_s[1:0], ~h2f_rst_n};
    end
    /* verilator lint_off PINCONNECTEMPTY */
    main_link u_link (.clk, .rst, .gp_out, .gp_in, .stb, .word, .sel_file(), .sel_ctl,
        .sel_osd_hdmi, .sel_osd_analog, .ctl_stb, .ctl_cmd, .ctl_idx, .ctl_end, .ans_sys, .ans_core, .hold,
        .btn_osd(bo_s[2]), .btn_user(bu_s[2]), .sw_dio(bd_s[2]), .hps_rst(hr_s[2]), .rst_req, .led_req);

    logic [15:0] cfg;
    logic        cfg_set;
    logic [11:0] vm_w, vm_hfp, vm_hs, vm_hbp, vm_h, vm_vfp, vm_vs, vm_vbp;
    logic        vm_rep, vm_hpol, vm_vpol, vm_start, vm_done, pll_wr;
    logic [5:0]  pll_addr;
    logic [31:0] pll_data;
    logic [7:0]  led_take, led_state;
    logic [4:0]  volume;
    logic [11:0] set_w, set_h;
    logic        free_scale;
    logic [2:0]  filter;
    logic        t_we, m_we, mk_on, mk_turn, mk_dbl;
    logic [8:0]  t_wa;
    logic [9:0]  t_wd;
    logic [7:0]  m_wa;
    logic [10:0] m_wd;
    logic [3:0]  mk_rows, mk_cols;
    logic [31:0] fb_base;
    logic [11:0] fb_w, fb_h;
    wire  [13:0] fb_stride = 14'd2048;
    logic dv, vga_h;                                 // direct video; HDMI's picture on the analog pins
    logic yc_on, ypbpr_a;                            // the colour encoder is on; YPbPr on the analog pins
    // 4:3, or no ratio: "Full screen", option bit 7 as in every Pinedra core, or bits 122:121 at 1 (Aspect ratio in the
    // menu text of programs made for the core on sys/), unless the ARM holds bit 7
    logic        ar_held, ar_full, q_fill;
    logic [11:0] ar_x, ar_y;
    always_ff @(posedge clk) begin
        q_fill       <= ar_held ? ar_full : opt[7] || opt[122:121] == 2'd1;
        {ar_x, ar_y} <= q_fill ? 24'd0 : {12'd4, 12'd3};
    end
    // (main is told of no framebuffer: it then takes the video's own size, as it is measured below)
    logic [2:0]  yc_p0;                              // the colour encoder, command 0x41
    logic [39:0] yc_inc;
    logic [16:0] yc_bst;
    logic        yc_sub;
    ctl_system #(.VS_WAIT_MAX(5_368_709)) u_sys (.clk, .rst, .ctl_stb, .ctl_cmd, .ctl_idx, .ctl_word(word), .ctl_end, .ans(ans_sys), .hold,
        .cfg, .cfg_set, .vm_w, .vm_hfp, .vm_hs, .vm_hbp, .vm_h, .vm_vfp, .vm_vs, .vm_vbp, .vm_rep, .vm_vrr(),
        .vm_hpol, .vm_vpol, .vm_lowlat(), .vm_start, .vm_done, .pll_wr, .pll_addr, .pll_data,
        .led_take, .led_state, .volume, .set_w, .set_h, .free_scale, .filter,
        .t_we, .t_wa, .t_wd, .mk_on, .mk_turn, .mk_dbl, .mk_rows, .mk_cols, .m_we, .m_wa, .m_wd,
        .lfb_en(), .lfb_flt(), .lfb_fmt(), .lfb_base(), .lfb_w(), .lfb_h(), .lfb_l(), .lfb_r(), .lfb_t(), .lfb_b(),
        .lfb_stride(), .lfb_busy(), .yc_p0, .yc_inc, .yc_bst, .yc_sub,
        .fb_en(1'b0), .fb_fmt(6'd0), .fb_w, .fb_h, .fb_base, .fb_stride,
        .ar_x, .ar_y, .ar_px(1'b0),
        .core_vs(vid_vs), .hdmi_vs(h_vs));

    logic [10:0]  key;
    logic [24:0]  mouse;
    logic [15:0]  mouse_ext, stick_l, stick_r;
    logic [31:0]  pad;
    logic [36:0]  pad_ev;
    /* verilator lint_off UNUSEDSIGNAL */
    logic [127:0] opt;
    logic         vid_31k;
    // Monitor Type as the raster and the ARM have it (0x2010 bit 25): an analog output at 31 kHz comes from the stored
    // picture, so the game draws the whole frame for it, and for HDMI. It stands from a session's start to its end: a game
    // reads it at power-on
    logic         mon24, in_sess;
    logic [1:0]   an_opt;
    always_ff @(posedge clk) if (!in_sess) mon24 <= opt[25] || an_opt == 2'd1 || (an_opt != 2'd2 && cfg[4]);
    /* verilator lint_on UNUSEDSIGNAL */
    logic [287:0] vmeas;
    logic [15:0] osd_hide, opt_new;                  // the menu lines hidden; the option word's bits 15:0 as the ARM sets them
    logic        opt_set, str_we;                    // a program's OSD lines, a character a clock
    logic [9:0]  str_wa;
    logic [7:0]  str_wd;
`include "build_id.v"
    // The menu text (framework/conf_rom.sv). A program on the ARM can put lines of its own over CONF_TAIL
    // (docs/HOST_PORT.md). Items Main does not draw (J, jn, V) stay the last: it counts them when a line is chosen
    localparam CONF_HEAD = {
        "KonamiHornet;;",
        "-;",
        // Pinedra's daemon shows it (0x60, bits 0 and 1) and watches it (0x2018 bit 63)
        "h0H1R[63],Quit to Pinedra Collection;",
        "h0H1-"
    };
    // Pinedra's Video page (bits 24:1), without its separators and its second line for Pinedra Collection, then this core's own
    // lines: 927 characters at most (conf_rom.sv), which tb_top checks
    localparam CONF_TAIL = {
        "P1,Video;",
        "h0P1-,Set in Pinedra Collection;",
        "H0P1O[7],Aspect ratio,Original,Full screen;",
        "H0P1O[2:1],Analog video,Auto,31 kHz (480p),15 kHz;",
        "H0P1O[4:3],15 kHz lines,Auto,Interlaced,Progressive;",
        "H0P1O[5],15 kHz refresh,60 Hz,50 Hz;",
        "H0P1O[6],VSync follows,HDMI,Analog video;",
        "H0P1O[12:8],CRT left/right,0,+2,+4,+6,+8,+10,+12,+14,+16,+18,+20,+22,+24,+26,+28,+30,-32,-30,-28,-26,-24,-22,-20,-18,-16,-14,-12,-10,-8,-6,-4,-2;",
        "H0P1O[17:13],CRT up/down,0,+1,+2,+3,+4,+5,+6,+7,+8,+9,+10,+11,+12,+13,+14,+15,-16,-15,-14,-13,-12,-11,-10,-9,-8,-7,-6,-5,-4,-3,-2,-1;",
        "H0P1O[24:20],CRT visible area,100%,99%,98%,97%,96%,95%,94%,93%,92%,91%,90%,89%,88%,87%,86%,85%,84%,83%,82%,81%,80%;",
        "H0P1O[19:18],CRT flicker filter,Off,Light,Full;",
        "O[25],Monitor Type,15KHz,24KHz;",
        "O[30],Screen Flip (V),Off,On;",
        "O[31],Screen Flip (H),Off,On;",
        "O[32],Skip Post,On,Off;",
        "R[62],Service Mode;",
        "R[0],Reset;",
        "J,A,B,X,Y,L,R,Select,Start;",
        "jn,A,B,X,Y,L,R,Select,Start;",
        "V,v",`BUILD_DATE
    };


    // main's linear framebuffer is not shown (section 9.2): the core part says so. Nor is there
    // an audio filter: with 0 for it main sends none, offers no menu entry for it and puts the
    // core's volume into the one it sends (section 15, 7). The scaler takes main's filter tables
    // (0x2B: 0x42) and there is a shadow mask on HDMI (0x3E: 1), section 24.
    ctl_core #(.CONF_HEAD(CONF_HEAD), .CONF_TAIL(CONF_TAIL), .ANS_SCALER(8'h42), .ANS_LFB(1'b0), .ANS_AFILTER(1'b0), .ANS_MASK(1'b1)) u_ctl (.clk, .rst, .ctl_stb, .ctl_cmd, .ctl_idx, .ctl_word(word), .ctl_end,
        .ans(ans_core), .key, .mouse, .mouse_ext, .pad, .stick_l, .stick_r, .pad_ev, .opt,
        .opt_set, .opt_new({opt[63:16], opt_new}),
        .osd_hide(osd_hide | {10'd0, dv, 5'd0}), .vmeas, .str_we, .str_wa, .str_wd);
    /* verilator lint_on PINCONNECTEMPTY */

    // ================================================================ the core
    logic        d3_rd, d3_we, d3_busy, d3_dout_ready, g1_rst;
    logic [28:0] d3_addr;
    logic [7:0]  d3_bcnt, d3_be;
    logic [63:0] d3_din, d3_dout;
    mem_guard #(.AW(29), .DW(64)) u_g1 (.clk, .rst, .stop(stop1_s[2]), .u_rst(g1_rst),
        .u_rd(d3_rd), .u_we(d3_we), .u_addr(d3_addr), .u_bcnt(d3_bcnt), .u_din(d3_din), .u_be(d3_be),
        .u_busy(d3_busy), .u_dout(d3_dout), .u_dout_ready(d3_dout_ready),
        .p_rd(p1_rd), .p_we(p1_we), .p_addr(p1_addr), .p_bcnt(p1_bcnt), .p_din(p1_din), .p_be(p1_be),
        .p_busy(p1_busy), .p_dout(p1_dout), .p_dout_ready(p1_dout_ready));

    // everything on clk begins again; asynchronous reasons come through stop1_s and rst_s
    logic [1:0] srst_s = 2'b11;
    always_ff @(posedge clk) srst_s <= {srst_s[0], g1_rst | rst};
    wire sys_reset = srst_s[1];
    // main's request, the OSD's reset, the user button
    logic restart = 1'b1;
    always_ff @(posedge clk) restart <= rst_req | opt[0] | cfg[1];

    // the board stays in reset until the DDR3 port has finished what the board started; arm_host sees to it
    wire  ddr_idle, host_brd_rst;
    logic board_reset = 1'b1;
    always_ff @(posedge clk) board_reset <= host_brd_rst | sys_reset;

    wire        a_req, a_ack;
    wire [18:0] a_addr;
    wire [3:0]  a_be;
    wire [31:0] a_wdata;
    wire        b_req, b_we, b_ack;
    wire [22:0] b_addr;
    wire [31:0] b_wdata, b_rdata;
    wire  [2:0] b_left;
    wire        c_req, c_ack;
    wire [18:0] c_addr;
    wire [127:0] c_rdata;
    wire        bs_read, bs_waitn, bs_rvalid;
    wire [27:0] bs_addr;
    wire [10:0] bs_burst;
    wire [31:0] bs_rdata, bs_rdata_hi;

    wire        vid_ce, vid_hb, vid_vb, vid_hs, vid_f1, weave;
    wire        vblank;
    wire [25:0] v_shown;
    wire [7:0]  vid_r, vid_g, vid_b;
    // hornet_ddr3's masters: the Voodoo's fbw, fbcw, fbaw, fbcr, fbar, tex and its memory FIFO's
    // ring, arm_host, then port S (the last is served first)
    wire [8:0]       bm_read, bm_write, bm_waitn, bm_rvalid, bm_rready;
    assign bm_rready[2:0] = '1; assign bm_rready[8:6] = '1;   // all but vraster's frame-buffer reads always take
    wire [8:0][31:0] bm_addr, bm_wdata;
    wire [8:0][10:0] bm_burst;
    wire [8:0][3:0]  bm_be;
    wire [31:0]      bm_rdata;
    // every master is wide (a 64-bit beat a handshake)
    wire [8:0][3:0]  bm_be_hi;
    wire [8:0][31:0] bm_wdata_hi;
    assign bm_be_hi[4:3] = '0; assign bm_be_hi[8] = '0;
    assign bm_wdata_hi[4:3] = '0; assign bm_wdata_hi[8] = '0;
    wire [31:0]      bm_rdata_hi;

    wire        hw_valid, hw_ready, brd_hw_ready, hr_valid, hr_ready, hr_rvalid, cg_ready;
    wire  [2:0] hw_sel;
    wire [21:0] hw_addr;
    wire  [3:0] hw_be;
    wire [31:0] hw_wdata, hr_rdata, st_comm;
    wire [13:0] hr_addr;
    wire [15:0] st_dsp_wr, st_swaps;
    wire        hw_cg = hw_sel == 3'd5;     // the CG ROM, to SDRAM
    assign hw_ready = hw_cg ? cg_ready : brd_hw_ready;

    logic [191:0] st_late;
    logic [2:0]  vid_late;
    logic [9:0]  vid_late_line;
    logic [13:0] vid_ready_k, vid_ready_v;
    logic        vid_ready, vid_checked, w_late, h_late;
    late_count u_late (.clk, .clr(board_reset), .late(vid_late), .late_line(vid_late_line), .f1(vid_f1), .ready(vid_ready),
        .checked(vid_checked), .ready_k(vid_ready_k), .ready_v(vid_ready_v), .w_late, .h_late, .a_late(underrun), .w(st_late));
    logic        pos_set, hwait, underrun;
    logic [31:0] pos, st_stall;
    logic [15:0] st_under;
    logic [23:0] wait_max;
    logic [79:0] scan_cfg;
    logic [5:0]  area;
    arm_host #(.PF(1'b1), .RELEASE(48'h0000_0002_0000)) host (
        .clk(clk), .rst(sys_reset), .restart(restart), .brd_rst(host_brd_rst), .brd_idle(ddr_idle),
        .m_read(bm_read[7]), .m_write(bm_write[7]), .m_addr(bm_addr[7]), .m_burst(bm_burst[7]), .m_be(bm_be[7]),
        .m_be_hi(bm_be_hi[7]), .m_wdata(bm_wdata[7]), .m_wdata_hi(bm_wdata_hi[7]), .m_waitn(bm_waitn[7]),
        .m_rvalid(bm_rvalid[7]), .m_rdata(bm_rdata), .m_rdata_hi(bm_rdata_hi),
        .hw_valid, .hw_ready, .hw_sel, .hw_addr, .hw_be, .hw_wdata,
        .hr_valid, .hr_ready, .hr_addr, .hr_rvalid, .hr_rdata,
        .st_comm, .st_dsp_wr, .st_swaps, .vblank,
        .fb_shown(32'h3F40_0000 + {6'h0, v_shown}),
        .ps2_key(key), .ps2_mouse(mouse), .ps2_mouse_ext(mouse_ext), .joy0(pad), .joy1(32'd0),
        .joy0_l(stick_l), .joy0_r(stick_r), .joy1_l(16'd0), .pads(pad_ev), .st_port({16'd0, st_under, st_stall}), .st_late,
        .st_wait({wait_max != 24'd0, 1'b1}), .pos_set, .pos, .wait_max, .scan_cfg, .area,
        .status({opt[63:26], mon24, opt[24:0]}),
        .osd_hide, .weave, .str_we, .str_wa, .str_wd, .ar_held, .ar_full, .an_opt, .in_sess, .opt_set, .opt_new
    );

    wire        d_we, d_ready;
    wire [25:0] d_addr;
    wire [15:0] d_din;
    hornet_cgload cgload (
        .clk(clk), .reset(sys_reset), .valid(hw_valid && hw_cg), .ready(cg_ready), .addr(hw_addr), .data(hw_wdata),
        .d_we, .d_addr, .d_din, .d_ready
    );

    hornet_board board (
        .clk(clk), .clk_dsp, .reset(board_reset),
        .hw_valid(hw_valid && !hw_cg), .hw_ready(brd_hw_ready), .hw_sel, .hw_addr(hw_addr[15:0]), .hw_be, .hw_wdata,
        .hr_valid, .hr_ready, .hr_addr, .hr_rvalid, .hr_rdata,
        .st_comm, .st_dsp_wr, .st_vblanks(), .st_swaps,
        .a_req, .a_addr, .a_be, .a_wdata, .a_ack,
        .b_req, .b_we, .b_addr, .b_wdata, .b_left, .b_ack, .b_rdata,
        .c_req, .c_addr, .c_ack, .c_rdata,
        .s_read(bs_read), .s_addr(bs_addr), .s_burst(bs_burst), .s_waitn(bs_waitn), .s_rvalid(bs_rvalid), .s_rdata(bs_rdata), .s_rdata_hi(bs_rdata_hi),
        .border(opt[77]), .vid_ce, .vid_de(), .vid_x(), .vid_y(), .vid_r, .vid_g, .vid_b,
        .vid_hb, .vid_vb, .vid_hs, .vid_vs, .vid_f1, .opt15(!mon24), .vid_overrun(),
        .vid_late, .vid_late_line, .vid_ready, .vid_checked, .vid_ready_k, .vid_ready_v,
        .v_fbw_read(bm_read[0]),  .v_fbw_write(bm_write[0]),  .v_fbw_waitn(bm_waitn[0]),
        .v_fbcw_read(bm_read[1]), .v_fbcw_write(bm_write[1]), .v_fbcw_waitn(bm_waitn[1]),
        .v_fbaw_read(bm_read[2]), .v_fbaw_write(bm_write[2]), .v_fbaw_waitn(bm_waitn[2]),
        .v_fbcr_read(bm_read[3]), .v_fbcr_write(bm_write[3]), .v_fbcr_waitn(bm_waitn[3]),
        .v_fbar_read(bm_read[4]), .v_fbar_write(bm_write[4]), .v_fbar_waitn(bm_waitn[4]),
        .v_tex_read(bm_read[5]),  .v_tex_write(bm_write[5]),  .v_tex_waitn(bm_waitn[5]),
        .v_fbw_addr(bm_addr[0]), .v_fbcw_addr(bm_addr[1]), .v_fbaw_addr(bm_addr[2]),
        .v_fbcr_addr(bm_addr[3]), .v_fbar_addr(bm_addr[4]), .v_tex_addr(bm_addr[5]),
        .v_fbw_burst(bm_burst[0]), .v_fbcw_burst(bm_burst[1]), .v_fbaw_burst(bm_burst[2]),
        .v_fbcr_burst(bm_burst[3]), .v_fbar_burst(bm_burst[4]), .v_tex_burst(bm_burst[5]),
        .v_fbw_be(bm_be[0]), .v_fbcw_be(bm_be[1]), .v_fbaw_be(bm_be[2]),
        .v_fbcr_be(bm_be[3]), .v_fbar_be(bm_be[4]), .v_tex_be(bm_be[5]),
        .v_fbw_wdata(bm_wdata[0]), .v_fbcw_wdata(bm_wdata[1]), .v_fbaw_wdata(bm_wdata[2]),
        .v_fbw_wdata_hi(bm_wdata_hi[0]), .v_fbw_be_hi(bm_be_hi[0]),
        .v_fbcw_wdata_hi(bm_wdata_hi[1]), .v_fbcw_be_hi(bm_be_hi[1]), .v_fbaw_wdata_hi(bm_wdata_hi[2]), .v_fbaw_be_hi(bm_be_hi[2]),
        .v_fbcr_rdata_hi(bm_rdata_hi), .v_fbar_rdata_hi(bm_rdata_hi),
        .v_mf_wdata_hi(bm_wdata_hi[6]), .v_mf_be_hi(bm_be_hi[6]), .v_mf_rdata_hi(bm_rdata_hi),
        .v_fbcr_wdata(bm_wdata[3]), .v_fbar_wdata(bm_wdata[4]), .v_tex_wdata(bm_wdata[5]),
        .v_fbw_rvalid(bm_rvalid[0]), .v_fbcw_rvalid(bm_rvalid[1]), .v_fbaw_rvalid(bm_rvalid[2]),
        .v_fbcr_rvalid(bm_rvalid[3]), .v_fbar_rvalid(bm_rvalid[4]), .v_tex_rvalid(bm_rvalid[5]),
        .v_fbcr_rready(bm_rready[3]), .v_fbar_rready(bm_rready[4]), .v_tex_rready(bm_rready[5]),
        .v_tex_rdata_hi(bm_rdata_hi), .v_tex_wdata_hi(bm_wdata_hi[5]), .v_tex_be_hi(bm_be_hi[5]),
        .v_fbw_rdata(bm_rdata), .v_fbcw_rdata(bm_rdata), .v_fbaw_rdata(bm_rdata),
        .v_fbcr_rdata(bm_rdata), .v_fbar_rdata(bm_rdata), .v_tex_rdata(bm_rdata),
        .v_mf_read(bm_read[6]), .v_mf_write(bm_write[6]), .v_mf_waitn(bm_waitn[6]), .v_mf_addr(bm_addr[6]),
        .v_mf_burst(bm_burst[6]), .v_mf_be(bm_be[6]), .v_mf_wdata(bm_wdata[6]), .v_mf_rvalid(bm_rvalid[6]),
        .v_mf_rdata(bm_rdata),
        .vblank(vblank), .vpos(), .v_displayed(), .v_base0(), .v_base1(), .v_shown,
        .ev_swapcmd(), .ev_v_write(), .ev_v_wait(), .v_dbg(),
        .v_ring_off(1'b0), .v_ring_bad(),
        .run(!board_reset), .ld_we(1'b0), .ld_sel(4'd0), .ld_addr(17'h0), .ld_data(32'h0),
        .ld_v_we(1'b0), .ld_v_addr(22'h0), .ld_v_data(32'h0), .ld_v_busy(),
        .dsp_dbg_exec(), .dsp_dbg_pc(), .dsp_dbg_op(), .dsp_dbg_sel(6'd0), .dsp_dbg_val(),
        .ev_dsp_idle(),
        .ev_dsp_unsup(),
        .dsp_dbg_pm_we(1'b0), .dsp_dbg_pm_addr(15'h0), .dsp_dbg_pm_wdata(48'h0),
        .dsp_dbg_dm_we(1'b0), .dsp_dbg_dm_addr(15'h0), .dsp_dbg_dm_wdata(32'h0),
        .dsp_dbg_we(1'b0), .dsp_dbg_wsel(8'd0), .dsp_dbg_widx(6'd0), .dsp_dbg_wdata(64'h0)
    );

    // port S as master 8
    assign bm_read[8]  = bs_read;
    assign bm_write[8] = 1'b0;
    assign bm_addr[8]  = {4'h3, bs_addr};
    assign bm_burst[8] = bs_burst;
    assign bm_be[8]    = 4'hF;
    assign bm_wdata[8] = 32'h0;
    assign bs_waitn    = bm_waitn[8];
    assign bs_rvalid   = bm_rvalid[8];
    assign bs_rdata    = bm_rdata;
    assign bs_rdata_hi = bm_rdata_hi;

    hornet_sdram sdram (
        .clk(clk), .clk_mem(clk), .init(sys_reset), .reset(sys_reset), .flush(board_reset),
        .SDRAM_A(sdram_a), .SDRAM_DQ(sdram_dq), .SDRAM_DQML(sdram_dqml), .SDRAM_DQMH(sdram_dqmh), .SDRAM_BA(sdram_ba),
        .SDRAM_nCS(sdram_cs_n), .SDRAM_nWE(sdram_we_n), .SDRAM_nRAS(sdram_ras_n), .SDRAM_nCAS(sdram_cas_n),
        .SDRAM_CLK(), .SDRAM_CKE(sdram_cke),
        .a_req(a_req && !board_reset), .a_addr, .a_be, .a_wdata, .a_ack,
        .b_req(b_req && !board_reset), .b_we, .b_addr, .b_wdata, .b_left, .b_ack, .b_rdata,
        .c_req(c_req && !board_reset), .c_addr, .c_ack, .c_rdata,
        .d_we, .d_addr, .d_din, .d_ready
    );

    hornet_ddr3 #(.N(9), .WIDE(9'h1FF), .PRI(5)) ddr3 (     // 5: vraster's texture fills
        .clk(clk), .reset(sys_reset), .drain(board_reset), .idle(ddr_idle),
        .m_read(bm_read), .m_write(bm_write), .m_addr(bm_addr), .m_burst(bm_burst), .m_be(bm_be), .m_wdata(bm_wdata), .m_waitn(bm_waitn), .m_rvalid(bm_rvalid), .m_rready(bm_rready), .m_rdata(bm_rdata),
        .m_be_hi(bm_be_hi), .m_wdata_hi(bm_wdata_hi), .m_rdata_hi(bm_rdata_hi),
        .DDRAM_BUSY(d3_busy), .DDRAM_BURSTCNT(d3_bcnt), .DDRAM_ADDR(d3_addr), .DDRAM_DOUT(d3_dout), .DDRAM_DOUT_READY(d3_dout_ready),
        .DDRAM_RD(d3_rd), .DDRAM_DIN(d3_din), .DDRAM_BE(d3_be), .DDRAM_WE(d3_we),
        .dbg(), .dbg_cmd(), .dbg_ret()
    );


    wire vid_de = !(vid_hb || vid_vb);

    // ================================================================ the analog picture
    // Two sources. The game's own raster, as the board makes it (24 kHz, or 15 kHz, interlaced where the game has no such
    // mode), with the picture's position; and Pinedra's scanout, which reads the stored picture and makes its five modes.
    // The settings are Pinedra's (its doc/CORE.md section 7): option bits 6:1 and 24:8, or the control block's 0x48, 0x70
    // and 0x78, and 0x8018 for the visible area. The game's raster is shown as long as it is what they ask for; with
    // Monitor Type at 24 kHz and Analog video at Auto it always is, since such a monitor shows neither of the scanout's rates.
    // A game that draws at 24 kHz for 31 kHz's sake (mon24) is never shown so: it has the scanout when the setting changes.
    logic        vid_50hz, vsync_analog, use_scan;
    logic [1:0]  vid_lines, pos_mix;
    logic [4:0]  pos_h, pos_v, pos_area;
    always_ff @(posedge clk) begin
        vid_31k      <= opt[2:1] == 2'd1 || (opt[2:1] != 2'd2 && cfg[4]);
        vid_50hz     <= opt[5];
        vid_lines    <= opt[4:3];
        vsync_analog <= opt[6];
        pos_h        <= pos_set ? pos[4:0]  : opt[12:8];
        pos_v        <= pos_set ? pos[12:8] : opt[17:13];
        pos_mix      <= pos_set ? pos[17:16] : opt[19:18];
        pos_area     <= area[5] ? area[4:0] : opt[24:20];
        use_scan     <= vid_31k || (mon24 && !opt[25]) || (opt[2:1] == 2'd2 && opt[25]) || (!opt[25] && (vid_50hz || vid_lines != 2'd0 ||
                        (pos_mix != 2'd0 && pos_mix != 2'd3) || pos_area != 5'd0 || scan_cfg != 80'd0));
    end

    // the game's raster, its syncs moved
    logic        n_ce, n_hs, n_vs, n_f1, n_de;
    logic [23:0] n_rgb;
    always_ff @(posedge clk) begin n_ce <= vid_ce; n_rgb <= {vid_r, vid_g, vid_b}; end
    sync_move u_move (.clk, .rst(sys_reset), .hpos(pos_h), .vpos(pos_v), .i_hs(vid_hs), .i_vs(vid_vs), .i_f1(vid_f1),
        .i_de(vid_de), .o_hs(n_hs), .o_vs(n_vs), .o_f1(n_f1), .o_de(n_de));

    // the scanout: in reset while it is not shown, so that it reads nothing then, and until its port owes it nothing
    logic        sc_run, sc_idle, sc_soon, sc_retimed, sc_ce, sc_hs, sc_vs, sc_de, sc_f1, sc_rd, sc_busy, sc_dr, a_have;
    logic [7:0]  sc_r, sc_g, sc_b, sc_bcnt;
    logic [28:0] sc_addr;
    logic [63:0] sc_dout;
    logic [1:0]  a_buf;
    logic [11:0] a_w, a_h;
    logic [2:0]  g0_s;
    always_ff @(posedge clk) begin
        g0_s   <= {g0_s[1:0], g0_rst};
        sc_run <= use_scan && !sys_reset && !g0_s[2] && (sc_run || sc_idle);
    end
    /* verilator lint_off PINCONNECTEMPTY */
    scanout u_scan (.clk, .rst(~sc_run), .cfg_31k(vid_31k), .cfg_50hz(vid_50hz), .cfg_lines(vid_lines), .cfg_hpos(pos_h),
        .cfg_vpos(pos_v), .cfg_blend(pos_mix), .cfg_scan(scan_cfg), .cfg_area(pos_area),
        .fb_base({9'd0, a_buf, 21'd0}), .fb_w(a_w), .fb_h(a_h), .fb_stride(14'd4096),
        .m_rd(sc_rd), .m_addr(sc_addr), .m_bcnt(sc_bcnt), .m_busy(sc_busy), .m_dout(sc_dout), .m_dout_ready(sc_dr),
        .vid_r(sc_r), .vid_g(sc_g), .vid_b(sc_b), .vid_hs(sc_hs), .vid_vs(sc_vs), .vid_de(sc_de), .vid_f1(sc_f1),
        .vid_ce(sc_ce), .underrun, .shown_base(), .soon(sc_soon), .taken(), .retimed(sc_retimed));
    /* verilator lint_on PINCONNECTEMPTY */

    // the one that is shown
    logic        v_ce, v_hs, v_vs, v_de, v_f1, v_retimed, scan_q;
    logic [23:0] v_rgb;
    always_ff @(posedge clk) begin
        scan_q    <= sc_run;
        v_retimed <= sc_retimed || scan_q != sc_run;
        {v_ce, v_hs, v_vs, v_de, v_f1} <= sc_run ? {sc_ce, sc_hs, sc_vs, sc_de, sc_f1} : {n_ce, n_hs, n_vs, n_de, n_f1};
        v_rgb <= !sc_run ? n_rgb : a_have ? {sc_r, sc_g, sc_b} : 24'd0;
    end

    vid_meter #(.CLK_MHZ(64)) u_meter (.clk, .rst, .ce(v_ce), .hs(v_hs), .vs(v_vs), .de(v_de), .f1(v_f1),
        .hdmi_vs(h_vs), .fb_w(12'd0), .fb_h(12'd0), .retimed(v_retimed), .fill(q_fill), .hold(sel_ctl), .vmeas);

    // ================================================================ HDMI
    logic        run, t_hpol, t_vpol, t_rep;
    logic [12:0] t_hact, t_hfp, t_hs, t_hbp;
    logic [11:0] t_vact, t_vfp, t_vs, t_vbp, m_w;
    vid_mode u_mode (.clk, .rst, .vm_start, .vm_done, .cfg_set, .pll_wr, .pll_addr, .pll_data,
        .vm_w, .vm_hfp, .vm_hs, .vm_hbp, .vm_h, .vm_vfp, .vm_vs, .vm_vbp, .vm_rep, .vm_hpol, .vm_vpol,
        .hdmi_vs(h_vs), .pll_locked(hdmi_ok), .run,
        .t_hact, .t_hfp, .t_hs, .t_hbp, .t_vact, .t_vfp, .t_vs, .t_vbp, .t_hpol, .t_vpol, .t_rep, .m_w,
        .mclk(clk1_50), .mrst, .m_write, .m_addr, .m_data, .m_wait, .m_reset);

    logic        vbl;
    logic [31:0] f_base;
    logic [13:0] f_stride;
    logic [11:0] f_w, f_h, g_y0, g_ph;
    logic [12:0] g_x0, g_pw;
    logic [1:0]  g_hmode, g_vmode;
    logic [25:0] g_hstep, g_vstep;
    /* verilator lint_off PINCONNECTEMPTY */
    vid_geom u_geom (.clk, .rst, .vbl, .fb_base, .fb_w, .fb_h, .fb_stride, .m_w, .m_h(t_vact), .m_rep(t_rep),
        .set_w, .set_h, .free_scale, .fill(q_fill), .ar_x, .ar_y, .ar_px(1'b0), .flt(filter != 3'd0),
        .f_base, .f_stride, .f_w, .f_h, .g_x0, .g_pw, .g_y0, .g_ph, .g_hmode, .g_vmode, .g_hstep, .g_vstep, .ok());
    /* verilator lint_on PINCONNECTEMPTY */

    // the framebuffer's reader, on the HPS's clock
    logic        v_rd, v_busy, v_dout_ready, g0_rst, fl, wt, shown;
    logic        u0_rd, u0_we, u0_busy, w_req, w_gnt, w_we, w_busy, w_last;
    logic [27:0] u0_addr, w_addr;
    logic [7:0]  u0_bcnt, w_bcnt;
    logic [127:0] w_din;
    logic [27:0] v_addr;
    logic [7:0]  v_bcnt;
    logic [127:0] v_dout;
    logic [10:0] want, sn;
    logic [1:0]  sk;
    logic        st_go;
    logic [4:0]  lb_we;
    logic [7:0]  lb_wa;
    logic [191:0] lb_wd;
    logic [9:0]  lb_off;
    /* verilator lint_off PINCONNECTEMPTY */
    mem_guard #(.AW(28), .DW(128)) u_g0 (.clk(clk_user), .rst(1'b0), .stop(stop0_s[2]), .u_rst(g0_rst),
        .u_rd(u0_rd), .u_we(u0_we), .u_addr(u0_addr), .u_bcnt(u0_bcnt), .u_din(w_din), .u_be(16'hFFFF),
        .u_busy(u0_busy), .u_dout(v_dout), .u_dout_ready(v_dout_ready),
        .p_rd(p0_rd), .p_we(p0_we), .p_addr(p0_addr), .p_bcnt(p0_bcnt), .p_din(p0_din), .p_be(p0_be),
        .p_busy(p0_busy), .p_dout(p0_dout), .p_dout_ready(p0_dout_ready));
    /* verilator lint_on PINCONNECTEMPTY */
    logic        v_dr, y_rd, y_busy, y_dr, fresh;
    logic [27:0] y_addr;
    logic [7:0]  y_bcnt;
    scan_port u_sport (.clk, .rst(g0_s[2] | sys_reset), .s_rd(sc_rd), .s_addr(sc_addr), .s_bcnt(sc_bcnt), .s_busy(sc_busy), .s_dout(sc_dout),
        .s_dout_ready(sc_dr), .idle(sc_idle),
        .mclk(clk_user), .mrst(g0_rst), .m_rd(y_rd), .m_addr(y_addr), .m_bcnt(y_bcnt), .m_busy(y_busy), .m_dout(v_dout), .m_dout_ready(y_dr));
    pic_port u_p0 (.clk(clk_user), .rst(g0_rst), .r_rd(v_rd), .r_addr(v_addr), .r_bcnt(v_bcnt), .r_busy(v_busy), .r_dr(v_dr),
        .s_rd(y_rd), .s_addr(y_addr), .s_bcnt(y_bcnt), .s_busy(y_busy), .s_dr(y_dr), .p_dr(v_dout_ready),
        .w_req, .w_gnt, .w_we, .w_addr, .w_bcnt, .w_busy, .w_last,
        .p_rd(u0_rd), .p_we(u0_we), .p_addr(u0_addr), .p_bcnt(u0_bcnt), .p_busy(u0_busy));
    pic_writer u_pic (.clk, .rst(sys_reset), .vrst(board_reset), .ce(vid_ce), .de(vid_de), .vs(vid_vs), .f1(vid_f1),
        .rgb({vid_r, vid_g, vid_b}), .weave, .out_w(g_pw[11:0]), .out_h(g_ph), .taken(f_base[22:21]), .vbl,
        .fb_base, .fb_w, .fb_h, .shown, .fresh, .late(w_late), .a_use(use_scan), .a_take(sc_soon || (use_scan && !sc_run)), .a_buf, .a_w, .a_h, .a_have,
        .mclk(clk_user), .mrst(g0_rst), .m_req(w_req), .m_gnt(w_gnt), .m_we(w_we), .m_addr(w_addr), .m_bcnt(w_bcnt),
        .m_din(w_din), .m_busy(w_busy), .m_last(w_last));
    vid_fetch u_fetch (.clk(clk_user), .rst(g0_rst), .f_base, .f_stride, .f_w, .f_h, .fl, .want, .wt, .sn, .sk, .st_go, .late(h_late),
        .m_rd(v_rd), .m_addr(v_addr), .m_bcnt(v_bcnt), .m_busy(v_busy), .m_dout(v_dout), .m_dout_ready(v_dr),
        .lb_we, .lb_wa, .lb_wd, .lb_off);

    // the pixel clock's side stops while the mode is changed
    logic [2:0] prst_s;
    always_ff @(posedge clk_hdmi or negedge run)
        if (!run) prst_s <= 3'b111;
        else      prst_s <= {prst_s[1:0], 1'b0};
    wire prst = prst_s[2];

    logic [23:0] s_rgb, s_rgb_m, h_rgb, k_rgb, hk_rgb;
    logic        s_hs, s_vs, s_de, h_hs, h_de, s_de_e, s_vs_e;
    // waiting for a frame (section 17): with a time at 0x50 HDMI's front porch goes on until a picture is finished that it
    // has not shown, or that time is over since it took the last. Not while the vertical sync follows the analog video,
    // as in Pinedra's cores (the count at 0x2008 is the game's either way), nor with direct video
    logic        new_pic;
    logic [2:0]  vbl_s;
    logic [23:0] age;                                // since the last take, in 10 ns: 25 for every 16 clocks
    logic [3:0]  ag;
    wire  [4:0]  agn = {1'b0, ag} + 5'd9;
    always_ff @(posedge clk) begin
        vbl_s <= {vbl_s[1:0], vbl};
        ag <= agn[3:0];
        if (vbl_s[1] && !vbl_s[2]) begin new_pic <= 1'b0; age <= 24'd0; end
        else if (!(&age[23:1])) age <= age + 24'd1 + 24'(agn[4]);
        if (fresh) new_pic <= 1'b1;
        hwait <= wait_max != 24'd0 && shown && !new_pic && age < wait_max && !vsync_analog && !dv;
        if (underrun && st_under != 16'hFFFF) st_under <= st_under + 16'd1;
        if (d3_busy && (d3_rd || d3_we)) st_stall <= st_stall + 32'd1;
        if (sys_reset) begin new_pic <= 1'b0; hwait <= 1'b0; st_under <= 16'd0; st_stall <= 32'd0; end
    end
    vid_scale u_scale (.clk(clk_hdmi), .rst(prst), .t_hact, .t_hfp, .t_hs, .t_hbp, .t_vact, .t_vfp, .t_vs, .t_vbp,
        .f_w, .g_x0, .g_pw, .g_y0, .g_ph, .g_hmode, .g_vmode,
        .g_hstep, .g_vstep, .black(~shown), .fwait(hwait), .fl, .want, .wt, .sn, .sk, .st(st_go),
        .wclk(clk_user), .lb_we, .lb_wa, .lb_wd, .lb_off, .tclk(clk), .t_we, .t_wa, .t_wd,
        .rgb(s_rgb), .rgb_m(s_rgb_m), .hs(s_hs), .vs(s_vs), .de(s_de), .de_e(s_de_e), .vs_e(s_vs_e), .vbl);
    // The shadow mask (section 24.5): the scaler's picture masked, three pixels later, into the
    // HDMI overlay beside the picture itself. The HDMI pins take the overlay over the masked one
    // (hk_rgb), the analog pins with the HDMI path's picture the overlay over the other (h_rgb):
    // the mask is HDMI's only, and the menu is never masked.
    vid_mask u_mask (.clk, .m_we, .m_wa, .m_wd, .mk_on, .mk_turn, .mk_dbl, .mk_rows, .mk_cols,
        .vclk(clk_hdmi), .i_rgb(s_rgb_m), .i_de_e(s_de_e), .i_vs_e(s_vs_e), .o_rgb(k_rgb));
    /* verilator lint_off PINCONNECTEMPTY */
    osd_layer u_osd_h (.clk, .rst, .stb, .word, .sel(sel_osd_hdmi), .menu_open(),
        .vclk(clk_hdmi), .ce(1'b1), .i_rgb(s_rgb), .i_hs(s_hs), .i_vs(s_vs), .i_de(s_de),
        .i_rgbx(k_rgb), .o_rgbx(hk_rgb),
        .o_rgb(h_rgb), .o_hs(h_hs), .o_vs(h_vs), .o_de(h_de));

    // ================================================================ the analog path and direct video
    logic [23:0] a_rgb, d_rgb, vga_rgb;
    logic        a_hs, a_vs, a_de, d_hs, d_vs, d_de, vga_hs_o, vga_vs_o, vga_de, vga_cs;
    osd_layer u_osd_a (.clk, .rst, .stb, .word, .sel(sel_osd_analog), .menu_open(),
        .vclk(clk), .ce(v_ce), .i_rgb(v_rgb), .i_hs(v_hs), .i_vs(v_vs), .i_de(v_de),
        .i_rgbx(24'd0), .o_rgbx(),
        .o_rgb(a_rgb), .o_hs(a_hs), .o_vs(a_vs), .o_de(a_de));
    /* verilator lint_on PINCONNECTEMPTY */

    // main's configuration: direct video; the HDMI path's picture on the analog pins
    always_ff @(posedge clk) begin
        dv    <= cfg[10] & ~cfg[12];
        vga_h <= cfg[2] | cfg[12];
        yc_on   <= yc_p0[0] & ~(cfg[2] | cfg[12]);
        ypbpr_a <= cfg[5] & ~(yc_p0[0] & ~(cfg[2] | cfg[12]));
    end

    // the colour encoder for composite and S-Video screens (section 19), and the carrier on the vertical sync's pin for
    // boards with an encoder of their own (section 32)
    logic        sc_out;
    logic [23:0] y_rgb;
    logic        y_hs, y_vs, y_de, y_enc, y_ph;
    yc_enc u_yc (.clk, .on(yc_on), .cvbs(yc_p0[1]), .pal(yc_p0[2]), .inc(yc_inc), .burst(yc_bst),
        .i_rgb(a_rgb), .i_hs(a_hs), .i_vs(a_vs), .i_de(a_de),
        .o_rgb(y_rgb), .o_hs(y_hs), .o_vs(y_vs), .o_de(y_de), .o_enc(y_enc), .o_ph(y_ph));
    always_ff @(posedge clk) sc_out <= y_ph | ~(yc_sub & cfg[3] & ~cfg[4] & ~cfg[5]);

    dv_out u_dv (.clk, .ce(v_ce), .rgb(y_rgb), .hs(y_hs), .vs(y_vs), .de(y_de), .csync(cfg[3]),
        .enc(y_enc), .o_rgb(d_rgb), .o_hs(d_hs), .o_vs(d_vs), .o_de(d_de));
    // The HDMI pins' clock: the pixel clock, or the core's video clock for direct video. Both
    // PLLs reach one clock multiplexer of the chip only (the fitter said so), and this is it.
    // (Its inputs 2 and 3 are the ones that take a PLL's clock.)
    logic clk_hout;
    clk_sel_u u_hsel (.inclk0x(1'b0), .inclk1x(1'b0), .inclk2x(clk_hdmi), .inclk3x(clk),
        .clkselect({1'b1, dv}), .ena(1'b1), .outclk(clk_hout));

    // the HDMI pins: their registers, and the clock turned round so that the transmitter takes
    // the data in the middle of a pixel. The pins are at one edge of the chip and the picture
    // is made wherever there is room: four registers on the way (one still on the pixel clock,
    // three on the pins' clock, where the choice for direct video is made).
    logic [26:0] hp1, hp2, hp3, hp4;
    always_ff @(posedge clk_hdmi) hp1 <= {h_de, h_hs, h_vs, hk_rgb};
    always_ff @(posedge clk_hout) begin
        hp2 <= dv ? {d_de, d_hs, d_vs, d_rgb} : hp1;
        hp3 <= hp2;
        hp4 <= hp3;
        {hdmi_de, hdmi_hs, hdmi_vs, hdmi_d} <= hp4;
    end
    clk_pin u_hck (.clk(clk_hout), .run(1'b1), .oe(1'b1), .pin(hdmi_clk));

    // The analog pins: a stage for each picture on its own clock, and the choice between the
    // two behind them (it changes only with main's configuration). So the pins have no
    // registers of their own; their bits may differ by a nanosecond or two.
    logic [23:0] va_rgb, vh_rgb;
    logic        va_hs, va_vs, va_de, va_cs, vh_hs, vh_vs, vh_de, vh_cs;
    analog_out u_ana_a (.clk, .sel_h(1'b0), .a_rgb(y_rgb), .a_hs(y_hs), .a_vs(y_vs), .a_de(y_de),
        .h_rgb(24'd0), .h_hs(1'b0), .h_vs(1'b0), .h_de(1'b0),
        .csync(cfg[3]), .ypbpr(ypbpr_a), .pol_h(1'b0), .pol_v(1'b0),
        .vga_rgb(va_rgb), .vga_hs(va_hs), .vga_vs(va_vs), .vga_de(va_de), .vga_cs(va_cs));
    analog_out u_ana_h (.clk(clk_hdmi), .sel_h(1'b1), .a_rgb(24'd0), .a_hs(1'b0), .a_vs(1'b0), .a_de(1'b0),
        .h_rgb, .h_hs, .h_vs, .h_de,
        .csync(cfg[3]), .ypbpr(cfg[5]), .pol_h(t_hpol), .pol_v(t_vpol),
        .vga_rgb(vh_rgb), .vga_hs(vh_hs), .vga_vs(vh_vs), .vga_de(vh_de), .vga_cs(vh_cs));
    assign vga_rgb  = vga_h ? vh_rgb : va_rgb;
    assign vga_hs_o = vga_h ? vh_hs  : va_hs;
    assign vga_vs_o = vga_h ? vh_vs  : va_vs & sc_out;
    assign vga_de   = vga_h ? vh_de  : va_de;
    assign vga_cs   = vga_h ? vh_cs  : va_cs;
    // the analog pixel clock, for the boards whose converter wants one
    wire clk_vga = vga_h ? clk_hdmi : clk;

    // ================================================================ sound
    logic        s_rd, s_busy, s_dout_ready, g2_rst, tick;
    logic [28:0] s_addr;
    logic [63:0] s_dout;
    logic [15:0] snd_l, snd_r;
    logic        i2s_bclk, i2s_lrclk, i2s_data, spdif, dac_l, dac_r;
    assign p2_bcnt = 8'd1;
    /* verilator lint_off PINCONNECTEMPTY */
    mem_guard #(.AW(29), .DW(64)) u_g2 (.clk(clk_aud), .rst(arst_s[2]), .stop(stop2_s[2]), .u_rst(g2_rst),
        .u_rd(s_rd), .u_we(1'b0), .u_addr(s_addr), .u_bcnt(8'd1), .u_din(64'd0), .u_be(8'd0),
        .u_busy(s_busy), .u_dout(s_dout), .u_dout_ready(s_dout_ready),
        .p_rd(p2_rd), .p_we(), .p_addr(p2_addr), .p_bcnt(), .p_din(), .p_be(),
        .p_busy(p2_busy), .p_dout(p2_dout), .p_dout_ready(p2_dout_ready));
    /* verilator lint_on PINCONNECTEMPTY */
    snd_ring u_snd (.clk(clk_aud), .rst(g2_rst), .spi_clk, .spi_ss_n, .spi_mosi, .spi_miso,
        .m_rd(s_rd), .m_addr(s_addr), .m_busy(s_busy), .m_dout(s_dout), .m_dout_ready(s_dout_ready),
        .volume, .tick, .out_l(snd_l), .out_r(snd_r));
    snd_out u_sout (.clk(clk_aud), .rate96(cfg[6]), .in_l(snd_l), .in_r(snd_r), .tick,
        .i2s_bclk, .i2s_lrclk, .i2s_data, .spdif, .dac_l, .dac_r);

    assign hdmi_mclk  = clk_aud;
    assign hdmi_bclk  = i2s_bclk;
    assign hdmi_lrclk = i2s_lrclk;
    assign hdmi_i2s   = i2s_data;

    // ================================================================ the board
    logic mcp, sd_none, io_scl_low, io_sda_low;
    wire  led_u = hw_valid && hw_cg;                 // the CG ROM is being copied
    wire  led_d = led_req;
    board_io u_board (.clk(clk2_50), .key_n, .sw, .pin_user_n(btn_user_n), .pin_osd_n(btn_osd_n),
        .pin_reset_n(btn_reset_n), .io_en_n, .sd_cd(alt_cd_spdif),
        .scl_low(io_scl_low), .sda_low(io_sda_low), .sda_in(io_sda),
        .led_power(1'b1), .led_disk(led_d), .led_user(led_u),
        .btn_osd, .btn_user, .mcp, .io_dig, .sd_none, .core_rst(btn_core_rst), .hps_cold_n(cold_rst_n));
    assign io_scl = io_scl_low ? 1'b0 : 1'bz;
    assign io_sda = io_sda_low ? 1'b0 : 1'bz;

    // the DE10-Nano's LEDs: user, disk, power, "the HDMI clock is locked"; main may take any over
    wire [7:0] led_own = {1'b0, hdmi_ok, 1'b0, 1'b1, 1'b0, led_d, 1'b0, led_u};
    always_ff @(posedge clk) led <= (led_take & led_state) | (~led_take & led_own);

    // the I/O board's pins are released with "digital I/O" and without a board
    wire io_off = io_dig | (~mcp & io_en_n);
    wire sog    = cfg[9];
    wire i2s_a  = sw_lo[0] | mcp;                    // the analog audio pins carry I2S

    assign vga_r  = io_off ? 6'bz : vga_rgb[23:18];
    assign vga_g  = io_off ? 6'bz : vga_rgb[15:10];
    assign vga_b  = io_off ? 6'bz : vga_rgb[7:2];
    assign vga_hs = io_off ? 1'bz : vga_hs_o;
    assign vga_vs = io_off ? 1'bz : vga_vs_o;

    // the colours' two low bits, for boards with 8-bit converters, where no second SD card is
    wire lowbits = ~io_off & (sd_none | mcp);
    assign sd2_clk = lowbits ? vga_rgb[9]  : 1'bz;
    assign sd2_cmd = lowbits ? vga_rgb[8]  : 1'bz;
    assign sd2_dat = lowbits ? {vga_rgb[17:16], vga_rgb[1:0]} : 4'bz;

    // the three sound pins from registers on the audio clock, placed in the pins' I/O cells (Pinedra.qsf,
    // FAST_OUTPUT_REGISTER), as MiSTer's framework since 2026-10-16: through logic only, a placement of the
    // core made the analog jack crackle there, and the I2S an expander board's DAC takes is on these pins
    logic aud_l_q, aud_r_q, aud_spdif_q;
    always_ff @(posedge clk_aud) begin
        aud_l_q     <= i2s_a ? i2s_bclk  : dac_l;
        aud_r_q     <= i2s_a ? i2s_data  : dac_r;
        aud_spdif_q <= i2s_a ? i2s_lrclk : spdif;
    end
    assign aud_l     = io_off ? 1'bz : aud_l_q;
    assign aud_r     = io_off ? 1'bz : aud_r_q;
    assign aud_spdif = io_off ? 1'bz : aud_spdif_q;
    // with an expander the card detect pin is S/PDIF: pulled low for a 0
    assign alt_cd_spdif = (mcp & ~spdif) ? 1'b0 : 1'bz;

    // LEDs: lit by pulling low. With an expander the LEDs are its own, and the pins carry the
    // analog picture's data enable, the sync for sync on green (low during the sync and high
    // between; low throughout when sync on green is off) and the analog pixel clock.
    assign led_power = io_off ? 1'bz : mcp ? vga_de : 1'b0;
    assign led_disk  = io_off ? 1'bz : mcp ? (sog & ~vga_cs) : (led_d ? 1'b0 : 1'bz);
    clk_pin u_vck (.clk(clk_vga), .run(mcp), .oe(~io_off & (mcp | led_u)), .pin(led_user));
    // the older boards make sync on green from this pin: high between the syncs, released
    // during them, never low
    assign alt_cs   = (~mcp & ~io_off & sog & ~vga_cs) ? 1'b1 : 1'bz;
    assign alt_clk  = 1'bz;
    assign alt_mosi = 1'bz;

    // switch 1: I2S on the user port
    assign user_io[2] = sw_lo[1] ? i2s_data  : 1'bz;
    assign user_io[4] = sw_lo[1] ? i2s_bclk  : 1'bz;
    assign user_io[5] = sw_lo[1] ? i2s_lrclk : 1'bz;
    assign {user_io[6], user_io[3], user_io[1:0]} = 4'bz;

    // not used
    assign {adc_convst, adc_sck, adc_sdi} = 3'bz;
endmodule

// A clock on a pin, turned round: the pin rises in the middle of the clock's period, so that
// whoever takes data with it finds the data steady. Through the pin's own double-rate cell.
// Without `run` the pin is low instead (an LED lit).
module clk_pin (
    input  logic clk,
    input  logic run,
    input  logic oe,
    output wire  pin
);
`ifdef VERILATOR
    assign pin = oe ? (run & ~clk) : 1'bz;
`else
    altddio_out #(.width(1), .oe_reg("UNREGISTERED"), .power_up_high("OFF"), .extend_oe_disable("OFF"),
                  .intended_device_family("Cyclone V"), .invert_output("OFF"), .lpm_type("altddio_out"))
        u_ddr (.datain_h(1'b0), .datain_l(run), .outclock(clk), .oe(oe), .dataout(pin),
               .aclr(1'b0), .aset(1'b0), .outclocken(1'b1), .sclr(1'b0), .sset(1'b0), .oe_out());
`endif
endmodule
