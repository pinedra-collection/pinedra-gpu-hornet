# hornet.sdc - Timing constraints of Hornet's CG board in Pinedra's framework

create_clock -name clk1_50 -period 20.000 [get_ports clk1_50]
create_clock -name clk2_50 -period 20.000 [get_ports clk2_50]
create_clock -name clk3_50 -period 20.000 [get_ports clk3_50]
derive_pll_clocks
derive_clock_uncertainty

# the PLL's clocks: clk 64 MHz, SDRAM's, clk_dsp
set clk_main [get_clocks {u_pll|altera_pll_i|general[0].gpll~PLL_OUTPUT_COUNTER|divclk}]
set clk_dsp  [get_clocks {u_pll|altera_pll_i|general[2].gpll~PLL_OUTPUT_COUNTER|divclk}]
set sdram_src [get_pins -compatibility_mode {u_pll|altera_pll_i|general[1].gpll~PLL_OUTPUT_COUNTER|divclk}]

# ---------------------------------------------------------------------------
# SDRAM I/O timing, Arcade-KonamiGX_MiSTer's block (from Arcade-Seta_MiSTer), for the same
# controller on the same module: SDRAM_CLK is PLL counter 1, clk_sys (64 MHz, counter 0) at 270
# degrees. The numbers are that block's assumed MT48LC16M16A2 -7E values, not measured here.
# A beat is captured on the second clk_sys edge after the memory's launch edge. No hold multicycle: a burst changes the
# data every clock, so the hold check belongs on the first edge, the default. At 180 degrees that hold was short by 1.6 to
# 3.5 ns (build_pf9); at 270 what the memory reads and what it is sent have about the same to spare.
# ---------------------------------------------------------------------------
set sdram_tAC   6.0
set sdram_tOH   2.7
set sdram_tDS   1.5
set sdram_tDH   0.8
set sdram_board 0.5
set sdram_board_min 0.1

create_generated_clock -name sdram_clk_pin -source $sdram_src [get_ports sdram_clk]

# read data crosses the board twice: the clock out, the data back
set_input_delay -clock sdram_clk_pin -max [expr {$sdram_tAC + 2 * $sdram_board}]     [get_ports {sdram_dq[*]}]
set_input_delay -clock sdram_clk_pin -min [expr {$sdram_tOH + 2 * $sdram_board_min}] [get_ports {sdram_dq[*]}]

set sdram_dq_regs [get_registers {*sdram:u_sdram|dq_in[*]}]
set_multicycle_path -setup 2 -from [get_clocks {sdram_clk_pin}] -to $sdram_dq_regs

set sdram_outs [get_ports {sdram_a[*] sdram_ba[*] sdram_dq[*] sdram_dqml sdram_dqmh sdram_ras_n sdram_cas_n sdram_we_n sdram_cs_n sdram_cke}]
set_output_delay -clock sdram_clk_pin -max [expr {$sdram_tDS + $sdram_board}]      $sdram_outs
set_output_delay -clock sdram_clk_pin -min [expr {-$sdram_tDH + $sdram_board_min}] $sdram_outs

# sharc2_alu's slow units: two clocks from mc_*, mb_* and w_trunc, four from avg_*
set_multicycle_path -setup 2 -from [get_registers {*u_alu|mc_* *u_alu|mb_*}]
set_multicycle_path -hold 1  -from [get_registers {*u_alu|mc_* *u_alu|mb_*}]
set_multicycle_path -setup 4 -from [get_registers {*u_alu|avg_x* *u_alu|avg_y*}]
set_multicycle_path -hold 3  -from [get_registers {*u_alu|avg_x* *u_alu|avg_y*}]

# Main sets the pixel clock for its mode, up to what the transmitter takes (165 MHz): the pixel clock's paths are asked
# for that much (Pinedra.sdc)
set_clock_uncertainty -setup -add -to [get_clocks {u_hpll|*}] 0.650

# the scaler's weights down the frame: worked out a line ahead, still for hundreds of clocks before wv_ld takes them
set scale_ws [get_registers {*u_scale|ws[*] *u_scale|ws1[*] *u_scale|ws2[*]}]
set_multicycle_path -setup 2 -from $scale_ws
set_multicycle_path -hold 1  -from $scale_ws

# Each of these is on its own: what crosses between them goes through flip-flops in a row, or is a value that stands
# still while it is taken. clk and clk_dsp cross only through hornet_cdc and the shared RAM's two ports
set_clock_groups -asynchronous \
    -group [add_to_collection $clk_main [get_clocks sdram_clk_pin]] \
    -group $clk_dsp \
    -group [get_clocks {u_hpll|*}] \
    -group [get_clocks {u_apll|*}] \
    -group [get_clocks {clk1_50}] \
    -group [get_clocks {clk2_50}] \
    -group [get_clocks {clk3_50}] \
    -group [get_clocks {*|fpga_interfaces|clocks_resets|h2f_user0_clk}] \
    -group [get_clocks {*|fpga_interfaces|peripheral_spim0|sclk_out}] \
    -group [get_clocks {*|fpga_interfaces|peripheral_i2c2|out_clk}]

# main's word is clocked by nothing the FPGA sees: its way to the first flip-flops is kept short and even
set_net_delay -max 4.000 -from [get_pins -compatibility_mode {*|fpga_interfaces|h2f_gp|gp_out[*]}] -to [get_registers {*main_link:u_link|o1[*]}]

# margin for the fitter alone, as in KonamiHornet.sdc; the timing analysis does not have it
if {$::TimeQuestInfo(nameofexecutable) eq "quartus_fit"} {
    set hdmi_clk [get_clocks {u_hpll|*divclk}]
    set_clock_uncertainty -add -setup 0.2 -from $hdmi_clk -to $hdmi_clk
    set_clock_uncertainty -add -setup 0.4 -from $clk_dsp -to $clk_dsp
    set_min_delay -from $clk_main -to [get_registers {*sharc2_lutram:*lutrama*}] 0.07
}
