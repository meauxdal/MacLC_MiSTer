# Mac LC II timing constraints, read after MacLC.sdc. That file's CPU
# exception names the 68020 kernel, so it matches nothing here.

set cpu_new [get_keepers -nowarn {*mc68030_lcii:cpu030|*}]
set cpu_all [get_keepers -nowarn {*TG68K030_Kernel:tg68k|*}]

if {[get_collection_size $cpu_new] > 0} {
	# Bender's 68030 needs no exceptions. Its registers run on clk_sys or on
	# clk_cpu, half of clk_sys from the same PLL, so the paths between them are
	# related-clock paths with one clk_sys period, and its slow paths are
	# registered on clk_cpu, which gives them two.
} elseif {[get_collection_size $cpu_all] > 0} {
	# TG68K with an MMU (MACLCII_TG68K).
	# The kernel and ALU registers change only on tg68_clkena, which never
	# pulses on consecutive clk_sys edges while cpu_turbo is 0. The PMMU inside
	# the kernel has no clock enable: every path into or out of it gets one
	# period. Also ungated: pmmu_rd_carry, the fmt_err_* debug registers,
	# pmmu_fault_was_cleared (set from the PMMU) and ALU Flags[7:5].
	set cpu_pmmu  [get_keepers {*TG68K030_Kernel:tg68k|TG68K_PMMU_030:*}]
	set cpu_free  [get_keepers -nowarn {*TG68K030_Kernel:tg68k|fmt_err_* *TG68K030_Kernel:tg68k|pmmu_rd_carry* *TG68K030_Kernel:tg68k|pmmu_fault_was_cleared* *TG68K030_ALU:ALU|Flags[5]* *TG68K030_ALU:ALU|Flags[6]* *TG68K030_ALU:ALU|Flags[7]*}]
	if {[get_collection_size $cpu_pmmu] == 0} {
		post_message -type error "MacLCII.sdc: PMMU registers not found"
	} else {
		set cpu_gated [remove_from_collection $cpu_all $cpu_pmmu]
		set cpu_gated [remove_from_collection $cpu_gated $cpu_free]
		set_multicycle_path -setup -end 2 -from $cpu_gated -to $cpu_gated
		set_multicycle_path -hold  -end 1 -from $cpu_gated -to $cpu_gated
	}
} else {
	post_message -type error "MacLCII.sdc: no 68030 registers found"
}
