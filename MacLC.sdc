# MacLC project timing constraints (read after sys/sys_top.sdc).
# A post-fit check must reject a partially loaded file, even if read_sdc
# logs its error and returns control to the caller.
set maclc_sdc_loaded 0
#
# ----------------------------------------------------------------------------
# TG68 kernel — two-period credit (restored 2026-09-15 after the loop fix);
# the HARD CAP era and its reasoning are kept below as history.
# ----------------------------------------------------------------------------
# History. From 2026-06-07 (29e1f69) to 2026-09-12 this block was
#   set_multicycle_path -setup -end 2 -from kernel -to kernel  (+ -hold -end 1)
# on the argument that the kernel (TG68KdotC_Kernel) only advances on
# tg68_clkena pulses that are always >= 2 clk_sys apart, so kernel reg->reg
# paths genuinely have two periods (61.5 ns) to settle. That argument is TRUE
# (re-verified 2026-09-12: every kernel and ALU register is clkena_lw/clkena_in
# gated, the inferred register-file M10Ks have clock enables on both ports, and
# the seed-7 fit runs fine with a worst kernel single-cycle slack of -7.2 ns).
#
# It is nevertheless UNSAFE as the fitter's objective, and it was the cause of
# the "STA met, hardware corrupt, differs per SEED" class that has dogged this
# core since June (July SCSI colour-icon noise -> the always-on anchor hack,
# August F-line bombs, the seed-8 corrupted-fetch fit, the 08-27 QuarkXPress
# Line-1111 hang, and 2026-09-12: same RTL, seed 7 clean, seed 5 hangs at the
# desktop, seed 4 freezes at the desktop, all reproducible). Why: the TG68
# decoder contains a 150-node STRUCTURAL combinational loop (Quartus Critical
# Warning 332081 "Estimating the delays through the loop", TG68KdotC_Kernel.vhd
# ~line 1656: setexecOPC is a function of setstate/next_micro_state, and the
# setstate mux trees use setexecOPC as a select — not a functional oscillator,
# the setexecOPC-guarded branches only set ALU operand-routing flags — but STA
# can only ESTIMATE delay through those mux trees). Given a 61.5 ns budget the
# fitter treats the whole kernel as non-critical and leaves its paths anywhere
# from 32 to 38 ns as STA sees them, with the loop-hidden remainder unbounded and
# re-rolled by every placement; on some seeds the real delay of one decode path
# for one instruction pattern exceeds the two periods that actually exist, and
# that instruction then fails deterministically (Quark typing, Finder start-up).
#
# Experiment E1 (2026-09-12): the seed-4 fit that froze at the desktop, rebuilt
# with ONLY this credit removed, closed the kernel at a single period to
# -0.165 ns (the fitter CAN compact the kernel to ~31 ns when it must) and is
# stable on hardware through boots, QuarkXPress typing and restarts.
#
# So: cap kernel-internal paths at ~one period. The fitter must keep the kernel
# compact (exactly the E1 fit), STA reports honestly against that cap, and the
# genuine two-period budget leaves ~29 ns of real margin for whatever the loop
# estimate under-reports. 32.0 ns = one 30.76 ns period + ~1.2 ns so a normal
# fit reports "met" (E1 worst 30.93 ns); a fit that cannot make 32 ns is a fit
# to reject, not to explain away. set_max_delay overrides any multicycle for
# these paths; hold stays the default single-cycle check. Do NOT restore the
# two-period credit "because the kernel really is two-cycle" — that is exactly
# how the loop's hidden delay gets a free hand. The clean long-term fix is to
# break the structural loop in the kernel so STA is exact; until then this cap
# is the guard. Scope is kernel-INTERNAL only, as before: the tg68k wrapper FSM
# and every CPU<->SDRAM/peripheral path are ordinary single-cycle paths.
#
# ★ 2026-09-15 — THE LOOP IS GONE (branch tg68-break-comb-loop). The mechanism
# described above was wrong: the only real edge was setexecOPC -> datatype (the
# MULU/MULS execute-phase "long" override, the sole setexecOPC-guarded datatype
# write in the decode process) -> the EA-build test
# `opcode(5 downto 3)="010" AND datatype="10"` (42ae7a6, the cmp.l (An) fix,
# 2026-06-02 — so the loop was three months old and not TG68K's) -> setstate /
# next_micro_state -> setexecOPC. Moving that one override to set_datatype
# (identical value at every consumer; see the comment at the MUL site in
# TG68KdotC_Kernel.vhd) removes the edge and adds none. Evidence, same SEED 4
# that failed this cap at -1.024 ns with the loop: no 332081/332125 anywhere,
# kernel-internal worst path 24.8 ns data delay (+6.86 ns against the cap), and
# the warning-count diff against that parent fit is exactly the loop's 135
# messages plus its "timing not met". Functional gates: verilator/tb_mul_modes.v
# (old vs new kernel bus logs identical, every addressing mode) and the boot
# CPU-trace diff. STA is now EXACT for the kernel, so the "loop-hidden
# remainder" argument above no longer applies. THE CAP STAYS for now as a
# policy choice (docs/tg68_comb_loop_plan.md, Phase A). Whether to give the
# genuine two-period budget back is Phase B: decided on hardware across seeds
# 4/5/7, never on STA alone (seed-8 precedent).
#
# ★ PHASE B PASSED 3/3 ON HARDWARE (2026-09-15 late evening, docs/
# tg68_comb_loop_plan.md §7): seeds 4, 5 and 7 with this credit, each booted
# twice, QuarkXPress typing, restart — all clean. Kernel-internal worst paths
# 30.5 / 29.7 / 32.1 ns against 61.5 ns (+28 to +29.5 ns); seed 7 would have
# FAILED the 32 ns cap by 0.1 ns, i.e. the 2.4 ns placement spread that was
# pass-or-fail under the cap is noise under the real budget. The September
# paragraphs above ("Do NOT restore the two-period credit") are kept as
# history: they were right WHILE the loop existed and are superseded by its
# removal. If the "STA met, hardware corrupt" class ever returns, the first
# question is whether a NEW loop or untimed path has appeared (grep 332125),
# not whether this credit is wrong.
#
# (Originally written as:) PHASE B UNDER TEST (2026-09-15, plan §4). With the
# loop gone and STA exact, the two-period credit is restored: every kernel and
# ALU register is clkena-gated and the kernel only advances on tg68_clkena
# pulses >= 2 clk_sys apart (re-verified 2026-09-12), so kernel-internal
# reg->reg paths genuinely have two periods. The hypothesis being tested is the
# September one: that the credit was unsafe ONLY because the loop hid delay
# from STA. Verdict comes from HARDWARE on seeds 4/5/7 (the 2026-09-12 trio:
# one clean, two desktop hangs from one RTL), never from STA. Any failure ->
# put the set_max_delay cap back (line kept below) and record the seed.
# Hold stays the default single-cycle check (-hold -end 1), as in June.
set_multicycle_path -setup -end 2 -from [get_keepers {*TG68KdotC_Kernel*}] -to [get_keepers {*TG68KdotC_Kernel*}]
set_multicycle_path -hold  -end 1 -from [get_keepers {*TG68KdotC_Kernel*}] -to [get_keepers {*TG68KdotC_Kernel*}]
# Phase A cap, retained for a one-line revert if Phase B fails on hardware:
# set_max_delay -from [get_keepers {*TG68KdotC_Kernel*}] -to [get_keepers {*TG68KdotC_Kernel*}] 32.0

# ----------------------------------------------------------------------------
# Peripheral (VPA) read-data register — SCSI read-path fit-stabilization.
# ----------------------------------------------------------------------------
# periph_din_reg (MacLC.sv) captures the peripheral read mux (dataControllerDataOut)
# one clk_sys stage before the CPU samples it on VPA/6800 cycles. Its deepest input
# cone is the SCSI CSR's scsi_bsy bit (scsi.v phase -> |target_bsy -> CSR -> far route
# -> 7-way mux) — historically THE fit-sensitive net that made the SCSI HD read fail
# on some builds (bit6/scsi_bsy read wrong, bit1/scsi_sel read right).
#
# Peripheral reads are E-paced: the kernel stalls at S_WAIT for the E-paced
# (phi2 && xVma) exit (near E-fall) and latches read data two ticks later at
# S_TAIL2, ALWAYS >= 5 clk_sys after the address/select settle (the VMA/E
# handshake takes at least one E quantum; rtl/tg68k/tg68k.v). So the cone into
# periph_din_reg genuinely has multiple clk_sys to resolve, not one. Credit a CONSERVATIVE 2x (61.6 ns @
# 32.5 MHz) — well inside the >=5-cycle window — so STA reports the real margin
# instead of over-constraining this E-paced read to a single 30.8 ns period (the
# "STA passes but HW fails" trap). periph_din_reg is only CONSUMED during VPA reads,
# when its input is held stable by the CPU; its fan-OUT (-> tg68_din_r, near the CPU)
# stays a normal single-cycle path and is deliberately NOT relaxed here.
set_multicycle_path -setup -end 2 -to [get_keepers {*periph_din_reg*}]
set_multicycle_path -hold  -end 1 -to [get_keepers {*periph_din_reg*}]

# ----------------------------------------------------------------------------
# Phase C: clk_sys -> SDRAM demand sequencer — NO multicycle. Deliberate.
# ----------------------------------------------------------------------------
# An earlier attempt (b48b60c, reverted here) credited these paths 2 destination
# periods on the theory that the t[0] start gate made the request data "a full
# clk_sys old" at capture. STA on the post-fit netlist DISPROVED it:
#   slack -6.710 ns, WINDOW 15.381 ns, tg68k|addr[16] -> sdram|sd_addr[12]
# i.e. the capture window is ONE clk_64 period, and the V8 address-translation
# cone needs ~22 ns. The constraint was hiding a 6.7 ns violation; the SDRAM was
# being handed a half-settled row/column address, which corrupted memory and
# bombed the guest (F-line, 2026-08-17). See docs/CPU_Perf_Log.md.
#
# The fix is structural instead: MacLC.sv registers the whole SDRAM request
# bundle (addr/din/ds/oe/we/flp_win/flp_guard) in clk_sys before it reaches the
# sequencer, so the deep cone terminates at a clk_sys flop with a full 30.76 ns
# period, and the sequencer captures from an adjacent register over a short
# route. Both legs are then honest single-cycle paths that STA checks for real.
# DO NOT re-add a multicycle here — if these paths fail, fix the pipelining.

# ----------------------------------------------------------------------------
# Pixel-clock domain (pll_video) CDC — false-path the 2FF synchronizer heads.
# ----------------------------------------------------------------------------
# The V8 scanout runs on clk_vid (pll_video, reconfigured 25.175/15.664/58.742
# MHz). sys_top.sdc decouples every clock domain with set_clock_groups, but
# its core-PLL pattern (*|pll|pll_inst|...) matches only the MAIN pll — the
# pll_video clock landed in NO group, so every framework path touching
# CLK_VIDEO (ascal video-in, OSD, HDMI transfer) was timed against unrelated
# domains: design-wide false violations (worst -27.9 ns, clk_sys TNS -89k).
# Declare it asynchronous to everything else, exactly like pll_hdmi/pll_audio.
#
# The deliberate clk_sys<->clk_vid crossings this blesses are all safe by
# construction: (a) dual-clock M10Ks (vram_bram framebuffer, ariel palette —
# no timed cross-port arc), (b) 2FF *_meta synchronizers (config into the
# video module, video-domain reset, VBL/HBL back into clk_sys), and (c) the
# quasi-static words_per_line bus into addrController's VRAM write packing —
# incoherent only across a monitor/depth change, when the guest redraws the
# whole screen anyway.
set native_video_clocks [get_clocks {emu|pllv|*|divclk}]
if {[get_collection_size $native_video_clocks] == 0} {
    error "Native video PLL clock was not found"
}
if {[get_collection_size [get_registers -nowarn {*crt_tv|*|capture_fifo|*}]] == 0} {
    set_clock_groups -asynchronous -group $native_video_clocks
} else {
    # Preserve native/memory Gray bounds and framework paths on shared selectors.
    set core_memory_clocks [get_clocks {*emu|pll|pll_inst|*|divclk}]
    set fifo_memory_clocks [remove_from_collection $core_memory_clocks $core_memory_clocks]
    foreach_in_collection core_clock $core_memory_clocks {
        if {abs([get_clock_info -period $core_clock] - 1000.0/65) < 0.01} {
            set fifo_memory_clocks [add_to_collection $fifo_memory_clocks \
                [get_clocks [get_clock_info -name $core_clock]]]
        }
    }
    if {[get_collection_size $fifo_memory_clocks] != 1} {
        error "Expected one capture FIFO memory clock"
    }
    set native_other_clocks [remove_from_collection [get_clocks *] \
        [add_to_collection $native_video_clocks $fifo_memory_clocks]]
    set_false_path -from $native_video_clocks -to $native_other_clocks
    set_false_path -from $native_other_clocks -to $native_video_clocks
    set native_keepers [get_keepers -nowarn {__tv_empty_collection__}]
    set memory_keepers [get_keepers -nowarn {__tv_empty_collection__}]
    set native_clock_pins [get_pins -compatibility_mode {*|clk}]
    foreach_in_collection native_clock $native_video_clocks {
        set native_keepers [add_to_collection $native_keepers \
            [get_fanouts -no_logic [get_clock_info -targets $native_clock]]]
        set native_keepers [add_to_collection $native_keepers \
            [get_fanouts -through $native_clock_pins [get_clock_info -targets $native_clock]]]
    }
    foreach_in_collection memory_clock $fifo_memory_clocks {
        set memory_keepers [add_to_collection $memory_keepers \
            [get_fanouts -no_logic [get_clock_info -targets $memory_clock]]]
    }
    set native_gray_receiver [get_registers {*crt_tv|*|capture_fifo|rd_gray_meta[*]*}]
    set memory_gray_receiver [get_registers {*crt_tv|*|capture_fifo|wr_gray_meta[*]*}]
    if {[get_collection_size $native_keepers] == 0 ||
        [get_collection_size $memory_keepers] == 0} {
        error "Native/FIFO memory clock fanout was not found"
    }
    foreach receiver [list $native_gray_receiver $memory_gray_receiver] {
        if {[get_collection_size $receiver] == 0} {
            error "Capture FIFO Gray synchronizer heads missing"
        }
    }
    set native_keepers [add_to_collection $native_keepers $native_gray_receiver]
    set memory_keepers [add_to_collection $memory_keepers $memory_gray_receiver]
    set_false_path -from $native_video_clocks \
        -to [remove_from_collection $memory_keepers $memory_gray_receiver]
    set_false_path -from $fifo_memory_clocks \
        -to [remove_from_collection $native_keepers $native_gray_receiver]
}

# Belt-and-braces documentation of the synchronizer heads (redundant with the
# clock group above, harmless).
set_false_path -to [get_keepers {*vmode_meta* *monid_meta*}]
# Test-pattern controls can be constants and disappear during synthesis.
set native_test_meta [get_keepers -nowarn {*tbyp_meta* *tsel_meta*}]
if {[get_collection_size $native_test_meta] != 0} {
    set_false_path -to $native_test_meta
}
set_false_path -to [get_keepers {*vidrst_meta* *vbl_meta* *hbl_meta*}]

# ----------------------------------------------------------------------------
# SDRAM interface I/O constraints (2026-09-12).
# ----------------------------------------------------------------------------
# Until now the SDRAM pins carried NO I/O constraints at all: report_ucp on the
# shipped builds listed all 16 SDRAM_DQ[*] inputs and the whole A/BA/DQ/DQM/cmd
# output set as unconstrained, so STA never checked the read data eye. The eye
# was therefore set by the fitter's routing alone — which is why a pure reseed
# (SEED 8 -> 4) shipped a core that hangs QuarkXPress with a Line-1111 F-line
# exception while the same RTL at another seed is clean. Full measurement and
# bisect: docs/plan_sdram_read_capture_2026-09-12.md.
#
# SDRAM_CLK is altddio_out(datain_h=0, datain_l=1) of clk_64, i.e. the INVERTED
# clk_64 — declare it as such so the chip's launch edges are modelled correctly.
#
# Delay values: Alliance AS4C32M16SB-7 (64/128 MB MiSTer modules; Winbond
# W9825G6KH-6 on the 32 MB module is equivalent):
#   tAC(CL2) 6.0 ns, tOH 2.5 ns, tIS(tDS) 1.5 ns, tIH(tDH) 0.8 ns,
#   plus ~0.5 ns of board trace allowance on the max numbers.
#
# The read capture is rtl/sdram.v's sd_data_q — a single I/O-cell register on
# the FALLING edge of clk_64. The chip launches on ITS rising edge (= a clk_64
# falling edge) and we capture on the NEXT clk_64 falling edge, which is the
# default single-cycle relationship: no multicycle is needed or wanted here.
# Measured eye at that register (three seeds, 0.04 ns spread): +2.2 ns setup,
# +6.5 ns hold — the edge sits early in an ~8.8 ns eye; the fat side is hold.
# From there the word is re-timed by sd_data_r (fabric, next falling edge:
# a full period for the I/O-cell -> core route) and consumed on the posedge
# after that; the floppy copy `dout` loads on that same falling edge. All of
# those are ordinary same-clock paths (negedge->negedge full period,
# negedge->posedge half period) that STA checks natively — nothing to add.
# ** If the pin capture is ever moved back to a posedge register, this must be
# re-derived — the pre-2026-09-12 STATE_READ capture needed
# `set_multicycle_path -setup -end 2` to be reported honestly at all. And a
# posedge stage directly behind sd_data_q does NOT close: that hand-off has
# half a period minus ~1.2 ns of I/O-cell clock skew against a ~6 ns route,
# and failed by -0.14..-0.64 ns on three seeds (2026-09-12). **
#
# sdram_clk is deliberately NOT added to the -exclusive clock groups in
# sys/sys_top.sdc: a clock that appears in no group stays related to every
# other clock, which is exactly what makes these paths get timed against
# clk_64 instead of being cut.
create_generated_clock -name sdram_clk -invert \
  -source [get_pins {emu|pll|pll_inst|altera_pll_i|general[0].gpll~PLL_OUTPUT_COUNTER|divclk}] \
  [get_ports {SDRAM_CLK}]

# chip -> FPGA (read data)
set_input_delay  -clock sdram_clk -max 6.5 [get_ports {SDRAM_DQ[*]}]
set_input_delay  -clock sdram_clk -min 2.5 [get_ports {SDRAM_DQ[*]}]

# FPGA -> chip (address, command, write data, byte masks)
set SDRAM_OUT [get_ports {SDRAM_A[*] SDRAM_BA[*] SDRAM_DQ[*] SDRAM_DQMH SDRAM_DQML SDRAM_nCAS SDRAM_nRAS SDRAM_nWE SDRAM_nCS}]
set_output_delay -clock sdram_clk -max  2.0 $SDRAM_OUT
set_output_delay -clock sdram_clk -min -0.8 $SDRAM_OUT

# ----------------------------------------------------------------------------
# SDRAM write data, clk_sys -> clk_mem: no hold check (2026-12-24).
# ----------------------------------------------------------------------------
# clk_sys and clk_mem leave the PLL on separate global networks, so every path
# that launches and captures on the same edge needs about 2 ns of routing
# added for hold. The write data into sdram|din_q is the largest group of
# them, 16 bits from each of three sources, and some fits had no room for it:
# LC II seed 4 -0.419 ns, TV525 seed 4 -0.241 and seed 7 -0.560.
#
# The check protects nothing here, because the data does not move on the edge
# that loads it. Each source is set no later than its request and is held
# until the controller has answered, at least one clk_mem after the load:
#   sdram_din_q    the CPU holds its data until after AS rises
#   sdram_dldin_q  floppy_sd.v and the ROM loader wait for dl_ack
#   m_din          eth_port_arb loads it one clk_sys before m_req
# SDRAM_CHECK_DIN in rtl/sdram.v tests this in simulation. Run it after any
# change to a write source. Setup is still checked. CPU addresses, byte enables
# and requests keep both checks: the floppy window is muxed into them, so they
# do change under a waiting request.
set sdram_write_load [get_registers -nowarn {*sdram|din_q[*]*}]
foreach source_pattern {
    {*emu|sdram_din_q[*]*} {*emu|sdram_dldin_q[*]*} {*eth_port_arb_i|m_din[*]*}
} {
    set source [get_registers -nowarn $source_pattern]
    if {[get_collection_size $source] != 0 && [get_collection_size $sdram_write_load] != 0} {
        set_false_path -hold -from $source -to $sdram_write_load
    } else {
        # Safe: the paths are then checked for hold as before.
        post_message -type warning "SDRAM write data hold exception found no registers for $source_pattern"
    }
}

# Independent TV raster. Keep memory crossings timed to their CDC budgets.
set tv525_clocks [get_clocks -nowarn {*tv525_pll|*|divclk}]
if {[get_collection_size [get_registers -nowarn {*crt_tv|*}]] != 0} {
    if {[get_collection_size $tv525_clocks] != 1} {error "Expected one TV PLL clock"}
    set tv_memory_clocks $fifo_memory_clocks
    set tv_other_clocks [remove_from_collection [get_clocks *] \
        [add_to_collection $tv525_clocks $tv_memory_clocks]]
    set_false_path -from $tv525_clocks -to $tv_other_clocks
    set_false_path -from $tv_other_clocks -to $tv525_clocks
    set_false_path -to [get_pins -compatibility_mode {*emu|tv_reset_pipe*|clrn}]
    set_false_path -to [get_registers {*tv_mem_reset_meta}]

    foreach pointer {wr rd} {
        set gray [get_registers [format {*crt_tv|*|capture_fifo|%s_gray[*]*} $pointer]]
        set meta [get_registers [format {*crt_tv|*|capture_fifo|%s_gray_meta[*]*} $pointer]]
        if {[get_collection_size $gray] == 0 || [get_collection_size $meta] == 0} {
            error "TV capture FIFO Gray endpoints missing"
        }
        # One bit changes per step, so the pointer is safe while its bits land
        # within one source clock: 15.4 ns for rd, 17 ns or more for wr. The
        # delay limit was 8.0 and a TV525 fit missed it by 0.044 ns (2026-12-25).
        set_max_delay 12.0 -from $gray -to $meta
        set_max_skew 8.0 -from $gray -to $meta
        # A loose minimum preserves Quartus 17 skew analysis on async heads.
        set_min_delay -100.0 -from $gray -to $meta
    }
    set_false_path -to [get_registers {*crt_tv|*|pair_meta *crt_tv|*|line_meta *crt_tv|*|pair_ack_meta *crt_tv|*|line_ack_meta *crt_tv|*|display_meta}]
    # Payloads remain held while their request/acknowledge toggles cross.
    foreach {source_pattern destination_pattern} {
        {*crt_tv|*|line_payload[*]} {*crt_tv|*|store|*}
        {*crt_tv|*|store|display_width[*]} {*crt_tv|*|picture_width[*]}
        {*crt_tv|*|store|display_height[*]} {*crt_tv|*|picture_height[*]}
    } {
        set payload [get_registers $source_pattern]
        set receivers [get_registers $destination_pattern]
        if {[get_collection_size $payload] == 0 || [get_collection_size $receivers] == 0} {
            error "TV held mailbox endpoint missing"
        }
        set_max_delay 20.0 -from $payload -to $receivers
        set_false_path -hold -from $payload -to $receivers
    }
}
# DDR3 port reset synchronizer (rtl tv_mem_reset_meta, present in every build).
set tv_mem_reset_head [get_registers -nowarn {*tv_mem_reset_meta}]
if {[get_collection_size $tv_mem_reset_head] != 0} {
    set_false_path -to $tv_mem_reset_head
}

# Ethernet mailbox bridge (tv_ddram_cdc pds_bridge, clk_sys -> clk_mem).
# Absent with MACLC_NO_ETHERNET. Payloads stay held across the toggle round
# trip, so their paths get a bounded delay instead of a full cut.
set ethernet_cdc [get_registers -nowarn {*pds_bridge|*}]
if {[get_collection_size $ethernet_cdc] != 0} {
    set_false_path -to [get_registers {*pds_bridge|request_meta *pds_bridge|acknowledge_meta}]
    set ethernet_command [get_registers {*pds_bridge|command_payload[*]}]
    set ethernet_command_regs [get_registers {*pds_bridge|reading *pds_bridge|address[*] *pds_bridge|writedata[*] *pds_bridge|byteenable[*]}]
    set ethernet_response [get_registers {*pds_bridge|response_payload[*]}]
    set ethernet_response_regs [get_registers {*pds_bridge|source_readdata[*]}]
    foreach endpoint [list $ethernet_command $ethernet_command_regs $ethernet_response $ethernet_response_regs] {
        if {[get_collection_size $endpoint] == 0} {error "Ethernet CDC payload endpoints missing"}
    }
    set_max_delay 30.0 -from $ethernet_command -to $ethernet_command_regs
    set_false_path -hold -from $ethernet_command -to $ethernet_command_regs
    set_max_delay 30.0 -from $ethernet_response -to $ethernet_response_regs
    set_false_path -hold -from $ethernet_response -to $ethernet_response_regs
}
# Fitter-only setup margin on the tightest HDMI scaler paths. Sign-off still
# checks the real PLL period.
if {$::quartus(nameofexecutable) eq "quartus_fit"} {
    set hdmi_out_clk [get_clocks -nowarn {pll_hdmi|pll_hdmi_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|divclk}]
    if {[get_collection_size $hdmi_out_clk] == 1} {
        set hdmi_target [expr {[get_clock_info -period $hdmi_out_clk] - 0.300}]
        # line end enables the vertical counters, frame end wraps them,
        # horizontal accumulator feeds the interpolation direction
        foreach {hdmi_src hdmi_dst} {
            {ascal:ascal|o_hcpt[*]}
            {ascal:ascal|o_vcpt_pre3[*] ascal:ascal|o_vcpt_pre2[*] ascal:ascal|o_vcpt_pre[*] ascal:ascal|o_vcpt[*]}
            {ascal:ascal|o_vcpt_pre3[*]}
            {ascal:ascal|o_vcpt_pre3[*] ascal:ascal|o_sync ascal:ascal|o_bibu}
            {ascal:ascal|o_hacc[*]}
            {ascal:ascal|o_dir[*]}
        } {
            set_max_delay -from [get_registers $hdmi_src] -to [get_registers $hdmi_dst] $hdmi_target
        }
        post_message "HDMI scaler fitter target $hdmi_target ns"
    } else {
        post_message -type warning "HDMI output clock not found, no scaler fitter margin"
    }
}
set maclc_sdc_loaded 1
