// tb_cpu030_mmu.v - the LC II's 68030 through the ROM's MMU turn-on.
//
// Runs mc68030_lcii, or tg68k_030 with MACLCII_TG68K, against a memory model
// with sdram.v's CPU handshake: the request bundle is registered once, a write
// takes its byte enables with the request, and cpu_done holds until the
// request drops. +ROM names a hex file of 16-bit words. Every bus cycle is
// printed. +STOP=<hex address> ends the run when an instruction fetch reaches
// it (PASS); +CLKS limits the run.
// +define+REAL_SDRAM (with TB_NO_TRISTATE) runs it on rtl/sdram.v and a chip
// model instead.
`timescale 1ns/1ps

module tb_cpu030_mmu;
	reg clk = 0;
	reg clk_cpu = 0;
	reg clk64 = 0;
	always #7.692 begin
		clk64 = ~clk64;
		if (clk64) begin
			clk = ~clk;
			if (clk) clk_cpu = ~clk_cpu;
		end
	end
	reg [1:0] phase = 0;
	always @(posedge clk) phase <= phase + 1'd1;
	reg reset = 1;

	wire [31:0] a;
	wire [15:0] dout;
	wire        as_n, rw, uds_n, lds_n, rst_n;
	wire  [2:0] fc;
	wire  [1:0] busstate;
	reg         done = 0;
	reg  [15:0] rdata = 16'hFFFF;

	wire rom = (a[23:20] == 4'hA) || (overlay && rw && a[23:20] == 4'h0);
	wire ram = !rom && (a[23:22] == 2'b00 || a[23:21] == 3'b100);
	wire mem = !as_n && (rom || ram) && fc != 3'b111;
	wire berr = !as_n && fc == 3'b111 && a[19:16] != 4'hF;
	wire dtack_n = !(mem ? done : (!as_n && !berr));

	reg [15:0] rom_mem [0:262143];
	reg [15:0] ram_mem [0:2097151];
	reg        overlay = 1;

	// registered request, as in MacLC.sv
	reg        q_oe = 0, q_we = 0, q_rom = 0, oe_d = 0;
	reg  [1:0] q_ds = 0;
	reg [20:0] q_a = 0;
	reg [15:0] q_d = 0;
	always @(posedge clk) begin
		q_oe  <= mem && rw;
		q_we  <= mem && !rw && ram;
		q_rom <= rom;
		q_ds  <= {!uds_n, !lds_n};
		q_a   <= a[23] ? {1'b0, a[20:1]} : a[21:1];
		q_d   <= dout;
		oe_d  <= q_oe && !done;
		if (!as_n && a[23:20] == 4'hA) overlay <= 0;
`ifndef REAL_SDRAM
		if (!(q_oe || q_we)) done <= 0;
		else if (!done && q_we) begin
			if (q_ds[1]) ram_mem[q_a][15:8] <= q_d[15:8];
			if (q_ds[0]) ram_mem[q_a][7:0]  <= q_d[7:0];
			if (q_ds == 0) begin
				$display("FAIL: write to %h with no byte strobe", {q_a, 1'b0});
				$finish;
			end
			done <= 1;
		end else if (!done && oe_d) begin
			rdata <= q_rom ? rom_mem[q_a[17:0]] : ram_mem[q_a];
			done  <= 1;
		end
`endif
	end

`ifdef REAL_SDRAM
	// rtl/sdram.v and a CL2 chip in place of the model above.
	wire        sd_cs, sd_we_n, sd_ras, sd_cas, sd_ready;
	wire [12:0] sd_addr;
	wire  [1:0] sd_dqm, sd_ba;
	wire [15:0] sd_o, s_dout;
	reg  [15:0] sd_i = 0;
	wire        s_done;
	always @* begin done = s_done; rdata = s_dout; end
	sdram sd (
		.sd_clk(), .sd_data(sd_o), .sd_data_in(sd_i), .sd_addr(sd_addr), .sd_dqm(sd_dqm), .sd_ba(sd_ba),
		.sd_cs(sd_cs), .sd_we(sd_we_n), .sd_ras(sd_ras), .sd_cas(sd_cas),
		.memory_ready(sd_ready), .init(1'b0), .clk_64(clk64), .clk_8(!phase[1]),
		.din(q_d), .dout(), .addr({2'b0, q_rom, q_rom ? {3'b0, q_a[17:0]} : q_a}), .ds(q_ds), .oe(q_oe), .we(q_we),
		.flp_win(1'b0), .flp_addr(24'd0), .flp_guard(1'b0),
		.dl_req(1'b0), .dl_slot(1'b0), .dl_addr(24'd0), .dl_din(16'd0), .dl_ack(),
		.eth_req(1'b0), .eth_we(1'b0), .eth_addr(24'd0), .eth_din(16'd0), .eth_ack(), .eth_dout(),
		.cpu_done(s_done), .cpu_dout(s_dout));
	reg  [11:0] row [0:3];
	reg  [21:0] rw_a;
	reg   [1:0] lat = 0;
	wire [21:0] ca = {sd_ba, row[sd_ba], sd_addr[7:0]};
	always @(posedge clk64) begin
		case ({sd_cs, sd_ras, sd_cas, sd_we_n})
			4'b0011: row[sd_ba] <= sd_addr[11:0];
			4'b0101: begin rw_a <= ca; lat <= 2; end
			4'b0100: begin
				if (!sd_dqm[1]) ram_mem[ca[20:0]][15:8] <= sd_o[15:8];
				if (!sd_dqm[0]) ram_mem[ca[20:0]][7:0]  <= sd_o[7:0];
			end
			default: ;
		endcase
		if (lat != 0 && {sd_cs, sd_ras, sd_cas, sd_we_n} != 4'b0101) lat <= lat - 1'd1;
		if (lat == 1) sd_i <= rw_a[21] ? rom_mem[rw_a[17:0]] : ram_mem[rw_a[20:0]];
	end
`endif

`ifndef MACLCII_TG68K
	wire phi2_due;
	mc68030_lcii cpu (
		.clk(clk), .clk_cpu(clk_cpu), .reset(reset), .phi1(!phi2_due), .phi2(phi2_due), .phi2_due(phi2_due),
		.addr(a), .fc(fc), .as_n(as_n), .uds_n(uds_n), .lds_n(lds_n), .rw_n(rw), .longword(),
		.dout(dout), .din(mem ? rdata : 16'hFFFF), .dtack_n(dtack_n), .berr(berr),
		.cacheable(mem && !overlay), .ipl(3'b111), .reset_n(rst_n),
		.E_PosClkEn(), .E_NegClkEn(), .vma_n(), .vpa_n(1'b1), .busstate(busstate));
`else
	tg68k_030 cpu (
		.clk(clk), .reset(reset), .phi1(!phase[0]), .phi2(phase[0]),
		.cpu(2'b10), .cpu_turbo(1'b0), .ram_size_bytes(27'd0), .fill_data_valid(1'b0),
		.dtack_n(dtack_n), .rw_n(rw), .as_n(as_n), .uds_n(uds_n), .lds_n(lds_n),
		.fc(fc), .reset_n(rst_n), .E(), .E_div(1'b1), .E_PosClkEn(), .E_NegClkEn(),
		.vma_n(), .vpa_n(1'b1), .br_n(1'b1), .bg_n(), .bgack_n(1'b1),
		.ipl(3'b111), .berr(berr), .din(mem ? rdata : 16'hFFFF), .dout(dout),
		.longword(), .addr(a), .busstate(busstate));
`endif

	reg [1023:0] f;
	reg   [31:0] stop;
	integer      clks, n = 0, quiet = 0;
	reg          as_d = 1;
	initial begin
		if (!$value$plusargs("ROM=%s", f)) begin $display("FAIL: +ROM needed"); $finish; end
		$readmemh(f, rom_mem);
		if (!$value$plusargs("STOP=%h", stop)) stop = 32'hFFFFFFFF;
		if (!$value$plusargs("CLKS=%d", clks)) clks = 200000;
		for (n = 0; n < 2097152; n = n + 1) ram_mem[n] = 0;
		n = 0;
		repeat (32) @(posedge clk);
`ifdef REAL_SDRAM
		wait (sd_ready);
		@(posedge clk);
`endif
		reset <= 0;
	end
	always @(posedge clk) if (!reset) begin
		n <= n + 1;
		as_d <= as_n;
		if (!as_d && as_n)
			$display("%0d fc%0d %s %h %h", n, fc_l, rw_l ? "R" : "W", a_l, rw_l ? rdata : d_l);
		if (!as_n) begin a_l <= a; fc_l <= fc; rw_l <= rw; d_l <= dout; end
		if (!as_n && fc[1:0] == 2'b10 && a == stop) begin
			$display("PASS: fetched %h after %0d clocks", stop, n);
			$finish;
		end
		if (n >= clks) begin $display("END: %0d clocks, a=%h as_n=%b", n, a, as_n); $finish; end
	end
	reg [31:0] a_l; reg [2:0] fc_l; reg rw_l; reg [15:0] d_l;
endmodule
