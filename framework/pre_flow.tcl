# pre_flow.tcl - Files made at every build: build_id.v (the date in the menu) and framework/ip/pll_core_one.v, Intel's PLL
# reconfiguration block for one C counter a reconfiguration, from the Quartus installation's file. Intel's block keeps the
# values of all 18 counters until the start; MiSTer's main and vid_mode.sv set one, whose values are still in usr_c_cnt_*.
set f [open build_id.v w]
puts $f "`define BUILD_DATE \"[clock format [clock seconds] -format %y%m%d]\""
close $f
set f [open [file join $::quartus(quartus_rootpath) .. ip altera altera_pll_reconfig altera_pll_reconfig_core.v] r]
set t [read $f]
close $f
set n [regsub -all {(= *)temp_c_cnt_(lo|hi|bypass_en|odd_duty_div_en) ?\[i\]} $t {\1usr_c_cnt_\2} t]
if {$n != 10 || [regexp {= *temp_c_cnt} $t]} { error "altera_pll_reconfig_core.v is not Quartus 17.0's: $n reads of the counters' copies, not 10" }
set f [open framework/ip/pll_core_one.v w]
puts -nonewline $f $t
close $f
