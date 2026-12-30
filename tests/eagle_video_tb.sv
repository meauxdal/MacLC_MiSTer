// iverilog -g2012 -DMACLCII -o /tmp/eagle rtl/{addrDecoder.v,addrController_top.v,vram_bram.sv,eagle_video.sv} tests/eagle_video_tb.sv && vvp /tmp/eagle
module eagle_video_tb #(parameter MISTER_SYNC = 0);
	reg clk = 0, pix = 0, reset = 1, ack = 0, rd = 0, claim = 0;
	reg [31:0] addr;
	reg [7:0] cfg;
	reg [15:0] data;
	reg [1:0] be = 3;
	wire [17:0] wa;
	wire we, hb, vb, hs, vs, white;
	wire lc_we;
	wire [17:0] lc_wa;

	addrController_top lc (
		.clk(clk), .clk16_hold(1'b0), ._cpuReset(1'b1),
		.cpuAddr(addr), ._cpuAS(1'b0), ._cpuRW(rd), .cpu_wr_ack(ack),
		.pds_claim(claim), .ram_config(cfg), .ram_config_phys(cfg),
		.ram_configured(1'b1), .words_per_line(11'd32),
		.vram_waddr(lc_wa), .vram_we(lc_we)
	);

	addrController_top #(.EAGLE(1)) bus (
		.clk(clk), .clk16_hold(1'b0), ._cpuReset(1'b1),
		.cpuAddr(addr), ._cpuAS(1'b0), ._cpuRW(rd), .cpu_wr_ack(ack),
		.pds_claim(claim), .ram_config(cfg), .ram_config_phys(cfg),
		.ram_configured(1'b1), .words_per_line(11'd32),
		.vram_waddr(wa), .vram_we(we)
	);
	eagle_video #(.MISTER_SYNC(MISTER_SYNC)) video (
		.clk_sys(clk), .waddr(wa[13:0]), .wdata(data), .be(be), .we(we),
		.clk_pix(pix), .reset(reset), .hblank(hb), .vblank(vb),
		.hsync_n(hs), .vsync_n(vs), .white(white)
	);

	task access(input integer address, input integer index);
		begin
			addr = address;
			ack = 0;
			#1 clk = 1;
			#1 clk = 0;
			if (we !== 0) $fatal(1, "early write");
			ack = 1;
			#1;
			if (we !== (index >= 0) || (index >= 0 && wa !== index[17:0]))
				$fatal(1, "cfg=%h addr=%h we=%b wa=%h", cfg, addr, we, wa);
			if (lc_we !== (addr == 'hf40000 || addr == 'hf40402) ||
			    (lc_we && lc_wa !== (addr == 'hf40000 ? 18'd0 : 18'd33)))
				$fatal(1, "LC VRAM addr=%h we=%b wa=%h", addr, lc_we, lc_wa);
			clk = 1;
			#1 clk = 0;
			if (we !== 0) $fatal(1, "repeated write");
		end
	endtask

	integer bank, base, i, x, y;
	reg [15:0] expected;
	initial begin
		for (bank = 0; bank < 4; bank = bank + 1) begin
			cfg = (bank << 6) | 'h24;
			base = 'h1f9a80 + (bank == 0 ? 0 : ('h100000 << bank));
			access(base, 0);
			access(base + 21886, 10943);
			access('h9f9a80, 0);
			access('h9feffe, 10943);
			access('h9f9a7e, -1);
			access('h9ff000, -1);
			access('hf40000, -1);
			access('hf40402, -1);
			access('hf40440, -1);
			if (bank != 0) access('h1f9a80, -1);
		end
		rd = 1;
		access(base, -1);
		rd = 0;
		claim = 1;
		access(base, -1);
		claim = 0;
		cfg = 'h64;
		for (i = 0; i < 10944; i = i + 1) begin
			data = (i * 137) ^ 'ha1b2;
			access('h3f9a80 + 2*i, i);
		end
		be = 2;
		data = 'h5aff;
		access('h9f9a80, 0);
		be = 1;
		data = 'hff83;
		access('h3f9a80, 0);
		#1 pix = 1;
		#1 pix = 0;
		reset = 0;
		for (i = 0; i <= 704*370; i = i + 1) begin
			x = i % 704;
			y = (i / 704) % 370;
			if ({hb,vb,hs,vs} !== {x < 192,y < 28,x < 14 || x >= (MISTER_SYNC ? 78 : 302),y >= 4})
				$fatal(1, "timing %d,%d", x, y);
			expected = (((y-28)*32 + (x-192)/16)*137) ^ 'ha1b2;
			if (y == 28 && x < 208) expected = 'h5a83;
			if (white !== (x >= 192 && y >= 28 && !expected[15-x%16]))
				$fatal(1, "pixel %d,%d", x, y);
			#1 pix = 1;
			#1 pix = 0;
		end
		$display("PASS Eagle mapping, byte writes and full raster");
	end
endmodule
