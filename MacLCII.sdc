# Mac LC II timing constraints, read after MacLC.sdc. That file's CPU
# exception names the 68020 kernel, so it matches nothing here.

# The kernel and ALU registers change only on tg68_clkena, which never pulses
# on consecutive clk_sys edges while cpu_turbo is 0. The PMMU inside the
# kernel has no clock enable: every path into or out of it gets one period.
# pmmu_rd_carry and the fmt_err_* debug registers are not gated either.
set cpu_all   [get_keepers {*TG68K030_Kernel:tg68k|*}]
set cpu_pmmu  [get_keepers {*TG68K030_Kernel:tg68k|TG68K_PMMU_030:*}]
set cpu_free  [get_keepers -nowarn {*TG68K030_Kernel:tg68k|fmt_err_* *TG68K030_Kernel:tg68k|pmmu_rd_carry*}]
if {[get_collection_size $cpu_all] == 0 || [get_collection_size $cpu_pmmu] == 0} {
	post_message -type error "MacLCII.sdc: CPU or PMMU registers not found"
} else {
	set cpu_gated [remove_from_collection $cpu_all $cpu_pmmu]
	set cpu_gated [remove_from_collection $cpu_gated $cpu_free]
	set_multicycle_path -setup -end 2 -from $cpu_gated -to $cpu_gated
	set_multicycle_path -hold  -end 1 -from $cpu_gated -to $cpu_gated
}
