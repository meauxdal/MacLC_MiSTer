// Fixed Classic II dot clock. Keep the pllv hierarchy for MacLC.sdc.
`timescale 1ns/10ps
module pll_eagle (
	input wire refclk,
	output wire outclk_0,
	output wire locked
);
	altera_pll #(
		.fractional_vco_multiplier("true"),
		.reference_clock_frequency("50.0 MHz"),
		.operation_mode("direct"),
		.number_of_clocks(1),
		.output_clock_frequency0("15.667200 MHz"),
		.phase_shift0("0 ps"),
		.duty_cycle0(50),
		.pll_type("General"),
		.pll_subtype("General")
	) altera_pll_i (
		.rst(1'b0), .refclk(refclk), .outclk(outclk_0),
		.locked(locked), .fboutclk(), .fbclk(1'b0)
	);
endmodule
