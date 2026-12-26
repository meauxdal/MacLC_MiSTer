/* tb_scc_gap.v - register accesses with short gaps between them.
 *
 * The bus interface must see an access end however briefly CS is high
 * between two cycles. A 68030 with cached code can leave less than one 8 MHz
 * period, so the gap may hold no cen pulse.
 *
 * Selects SDLC mode and Enter Hunt on both channels as the LocalTalk driver
 * does, back to back, at every gap length and clock phase. RR0 must then
 * show the hunt bit twice, and RR12 the byte written to WR12.
 *
 * Build and run, from verilator/:
 *   verilator --binary -j 0 -Wno-fatal --timescale 1ns/1ps -I../rtl \
 *     --Mdir <dir> --top-module tb_scc_gap tb_scc_gap.v \
 *     ../rtl/scc.v ../rtl/uart/txuart.v ../rtl/uart/rxuart.v
 */
`timescale 1ns/1ps

module tb_scc_gap;
	reg clk = 0;
	always #15.384 clk = ~clk;

	reg [1:0] phase = 0;
	always @(posedge clk) phase <= phase + 1'b1;
	wire cep = (phase == 2'd0);
	wire cen = (phase == 2'd2);

	reg        reset_hw = 1;
	reg        cs = 0, we = 0;
	reg  [1:0] rs = 0;
	reg  [7:0] wdata = 0;
	wire [7:0] rdata;
	reg  [7:0] q;

	scc dut (
		.clk(clk), .cep(cep), .cen(cen), .rtxc_en(1'b0),
		.reset_hw(reset_hw),
		.cs(cs), .we(we), .rs(rs), .wdata(wdata), .rdata(rdata), ._irq(),
		.rxd(1'b1), .txd(), .cts(1'b1), .rts(),
		.rxd_b(1'b1), .txd_b_out(),
		.dcd_a(1'b1), .dcd_b(1'b1), .wreq()
	);

	integer gap, start, side, bad, total;
	reg done = 0;

	// One E-paced cycle: CS for 20 clocks, then low for gap clocks.
	task access(input w, input [7:0] d);
		begin
			cs <= 1; we <= w; wdata <= d; rs <= {1'b0, side[0]};
			repeat (19) @(posedge clk);
			q = rdata;
			@(posedge clk);
			cs <= 0; we <= 0;
			repeat (gap) @(posedge clk);
		end
	endtask

	task check(input [7:0] got, input [7:0] mask, input [7:0] want, input [63:0] what);
		if ((got & mask) != want) begin
			bad = bad + 1;
			$display("FAIL %0s ch=%0d gap=%0d phase=%0d: got %02x", what, side, gap, start, got);
		end
	endtask

	initial begin
		bad = 0; total = 0;
		for (side = 0; side < 2; side = side + 1)
		for (gap = 1; gap <= 6; gap = gap + 1)
		for (start = 0; start < 4; start = start + 1) begin
			reset_hw <= 1; repeat (12) @(posedge clk); reset_hw <= 0;
			repeat (20) @(posedge clk);
			while (phase != start[1:0]) @(posedge clk);
			access(1, 8'h04); access(1, 8'h20);
			access(1, 8'h0c); access(1, 8'h5a);
			access(1, 8'h03); access(1, 8'hd9);
			access(0, 8'h00); check(q, 8'h10, 8'h10, "hunt 1");
			access(0, 8'h00); check(q, 8'h10, 8'h10, "hunt 2");
			access(1, 8'h0c); access(0, 8'h00); check(q, 8'hff, 8'h5a, "RR12");
			total = total + 1;
			cs <= 0; repeat (20) @(posedge clk);
		end
		done = 1;
	end

	// Separate block: Verilator 5.032 reads the counters too early in the loop's block.
	always @(posedge clk) if (done) begin
		if (bad == 0 && total == 48) $display("RESULT: PASS, %0d cases", total);
		else $display("RESULT: FAIL, %0d cases, %0d bad reads", total, bad);
		$finish;
	end
endmodule
