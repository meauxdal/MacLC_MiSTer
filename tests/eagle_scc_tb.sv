// iverilog -g2012 -s eagle_scc_tb tests/eagle_scc_tb.sv rtl/scc.v rtl/uart/{rx,tx}uart.v
module eagle_scc_tb;
	bit clk, phase, reset = 1, cs, channel;
	int pclk;
	bit [7:0] data;
	wire irq_n;
	scc #(.PCLK_ZERO_COUNT(1)) dut(
		.clk(clk), .cep(!phase), .cen(phase), .rtxc_en(1'b0), .reset_hw(reset),
		.cs(cs), .we(1'b1), .rs({1'b0,channel}), .wdata(data), ._irq(irq_n),
		.rxd(1'b1), .rxd_b(1'b1), .cts(1'b1), .dcd_a(1'b1), .dcd_b(1'b1)
	);
	task tick;
		begin
			if (!phase) pclk++;
			#1 clk = 1;
			#1 clk = 0;
			phase = !phase;
		end
	endtask
	task write_byte(input [7:0] value);
		begin
			tick();
			cs = 1;
			data = value;
			tick();
			cs = 0;
			repeat (4) tick();
		end
	endtask
	task wr(input [7:0] index, value);
		begin
			write_byte(index);
			write_byte(value);
		end
	endtask
	initial begin
		repeat (8) tick();
		reset = 0;
		for (integer i = 0; i < 2; i++) begin
			channel = i;
			wr(9, 'hc0);
			wr(12, 'hff);
			wr(13, 'hff);
			wr(14, 0);
			wr(14, 3);
			pclk = 2; // Two PCLKs since WR14 enabled the counter.
			wr(15, 2);
			write_byte('h10);
			wr(1, 1);
			wr(9, 'h0a);
			repeat (2) begin
				while (pclk < 65536) repeat (2) tick();
				if (irq_n !== 1) $fatal(1, "Early IRQ");
				repeat (2) tick();
				if (irq_n !== 0) $fatal(1, "Missing IRQ");
				pclk = 0;
				write_byte('h10);
				if (irq_n !== 1) $fatal(1, "WR0 failed to clear IRQ");
			end
			repeat (65538) repeat (2) tick();
			if (irq_n !== 0) $fatal(1, "Missing IRQ before reset");
			wr(9, channel ? 'h4a : 'h8a);
			if (irq_n !== 0) $fatal(1, "Other channel reset cleared IRQ");
			wr(9, channel ? 'h8a : 'h4a);
			if (irq_n !== 1) $fatal(1, "Channel reset left IRQ pending");
			if ((channel ? dut.latch_open_a : dut.latch_open_b) !== 1)
				$fatal(1, "Channel reset left status latch closed");
			wr(14, 0);
		end
		$display("PASS Eagle SCC zero count, WR0 acknowledge and channel reset");
	end
endmodule
