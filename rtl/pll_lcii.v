// The LC's PLL (pll/pll_0002.v) with a third output for the LC II's 68030:
// 16.25 MHz, half of clk_sys, rising with it. The inner instance names match
// pll.v's, so the clock names in the .sdc files hold for both.
`timescale 1ns/10ps
module pll_lcii (
	input  wire refclk,
	output wire outclk_0,   // 65 MHz
	output wire outclk_1,   // 32.5 MHz
	output wire outclk_2,   // 16.25 MHz
	output wire locked
);
	pll_lcii_pll_0002 pll_inst (
		.refclk   (refclk),
		.outclk_0 (outclk_0),
		.outclk_1 (outclk_1),
		.outclk_2 (outclk_2),
		.locked   (locked)
	);
endmodule

// "pll_0002" in the name picks up the assignments in pll/pll_0002.qip.
module pll_lcii_pll_0002 (
	input  wire refclk,
	output wire outclk_0,
	output wire outclk_1,
	output wire outclk_2,
	output wire locked
);
	altera_pll #(
		.fractional_vco_multiplier("true"),
		.reference_clock_frequency("50.0 MHz"),
		.operation_mode("direct"),
		.number_of_clocks(3),
		.output_clock_frequency0("65.000000 MHz"),
		.phase_shift0("0 ps"),
		.duty_cycle0(50),
		.output_clock_frequency1("32.500000 MHz"),
		.phase_shift1("0 ps"),
		.duty_cycle1(50),
		.output_clock_frequency2("16.250000 MHz"),
		.phase_shift2("0 ps"),
		.duty_cycle2(50),
		.pll_type("General"),
		.pll_subtype("General")
	) altera_pll_i (
		.rst      (1'b0),
		.outclk   ({outclk_2, outclk_1, outclk_0}),
		.locked   (locked),
		.fboutclk (),
		.fbclk    (1'b0),
		.refclk   (refclk)
	);
endmodule
