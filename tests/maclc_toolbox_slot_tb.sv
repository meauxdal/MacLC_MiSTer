module maclc_toolbox_slot_tb;
	reg clk = 0, mounted = 0, readonly = 0, ack = 0;
	reg tb_rd = 0, tb_wr = 0, cdtb_rd = 0, cdtb_wr = 0;
	wire tb_ack, cdtb_ack, tb_mounted, cdtb_mounted, ext_floppy_ready;
	wire rd, wr;
	wire [31:0] lba;
	wire [15:0] buff_din;

	maclc_toolbox_slot dut (
		.tb_lba(32'd7), .cdtb_lba(32'd2),
		.tb_buff_din(16'h1234), .cdtb_buff_din(16'h5678), .*
	);

	task tick;
		begin
			#5 clk = 1;
			#5 clk = 0;
		end
	endtask

	initial begin
		mounted = 1;
		readonly = 1;
		tick;
		if ({tb_mounted, cdtb_mounted, ext_floppy_ready} !== 3'b100) $fatal(1, "legacy mount");
		readonly = 0;
		tick;
		if ({tb_mounted, cdtb_mounted, ext_floppy_ready} !== 3'b011) $fatal(1, "changer mount");
		mounted = 0;
		tick;
		if ({tb_mounted, cdtb_mounted, ext_floppy_ready} !== 3'b001) $fatal(1, "mount latch");

		cdtb_wr = 1;
		tick;
		if ({rd, wr, lba} !== {2'b01, 32'h80000002}) $fatal(1, "changer request");
		ack = 1;
		tick;
		cdtb_wr = 0;
		tb_rd = 1;
		repeat (3) begin
			tick;
			if ({rd, wr, tb_ack, cdtb_ack, buff_din} !== {4'b0001, 16'h5678})
				$fatal(1, "changer lost ownership");
		end
		ack = 0;
		repeat (2) tick;
		if ({rd, wr, lba} !== {2'b10, 32'd7}) $fatal(1, "file request");
		ack = 1;
		tick;
		tb_rd = 0;
		cdtb_rd = 1;
		tick;
		if ({rd, wr, tb_ack, cdtb_ack, buff_din} !== {4'b0010, 16'h1234})
			$fatal(1, "file lost ownership");
		ack = 0;
		repeat (2) tick;
		if ({rd, wr, lba} !== {2'b10, 32'h80000002}) $fatal(1, "changer read");
		$display("PASS maclc_toolbox_slot");
		$finish;
	end
endmodule
