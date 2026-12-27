// mc68030_lcii.sv - Bender's 68030 on the LC II's 16-bit bus.
//
// Presents the signals tg68k_030 presents, so either CPU fits the same
// socket. clk_cpu is half of clk, from the same PLL with its rising edges on
// clk's. The CPU's bus states change on every clk edge: AS falls and rises,
// and DTACK is sampled, on clk_cpu's falling edge, and read data is taken two
// clk edges after DTACK. That is the timing sdram.v's early done expects.
//
// phi1 and phi2 must alternate with phi2 high in the clk period that ends on
// clk_cpu's falling edge. phi2_due says when that is.

module mc68030_lcii (
	input  wire        clk,
	input  wire        clk_cpu,
	input  wire        reset,
	input  wire        phi1,
	input  wire        phi2,
	output wire        phi2_due,

	output wire [31:0] addr,
	output wire  [2:0] fc,
	output wire        as_n,
	output wire        uds_n,
	output wire        lds_n,
	output wire        rw_n,
	output wire        longword,   // this cycle is part of a 32-bit operand
	output wire [15:0] dout,
	input  wire [15:0] din,
	input  wire        dtack_n,
	input  wire        berr,
	input  wire        cacheable,  // the addressed device may be cached
	input  wire  [2:0] ipl,
	output wire        reset_n,    // low while a RESET instruction runs

	// 6800-style cycles for the VIA and the other E-paced devices
	output wire        E_PosClkEn,
	output wire        E_NegClkEn,
	output wire        vma_n,
	input  wire        vpa_n,

	output wire  [1:0] busstate    // 00 fetch, 10 read, 11 write
);

	// ------------------------------------------------------------------
	// Clock phase
	// ------------------------------------------------------------------
	logic cpu_tog, cpu_tog_d;
	initial begin
		cpu_tog   = 1'b0;
		cpu_tog_d = 1'b0;
	end
	always @(posedge clk_cpu) cpu_tog   <= ~cpu_tog;
	always @(posedge clk)     cpu_tog_d <= cpu_tog;
	assign phi2_due = (cpu_tog != cpu_tog_d);

	logic       reset_q;
	logic [2:0] ipl_q;
	initial begin
		reset_q = 1'b1;
		ipl_q   = 3'b111;
	end
	always @(posedge clk_cpu) begin
		reset_q <= reset;
		ipl_q   <= reset ? 3'b111 : ipl;
	end

	// ------------------------------------------------------------------
	// CPU
	// ------------------------------------------------------------------
	wire [31:0] cpu_do;
	wire  [1:0] siz;
	wire        ocs_n, reset_oe;
	wire        iack  = (fc == 3'b111) && (addr[19:16] == 4'hF);
	wire        ready;

	// The microcode differs from Bender's in two places. At $6B6, a PMOVE to TC,
	// SRP or CRP goes on with the instructions already prefetched, as a real
	// 68030 does, instead of fetching them again. The LC II ROM turns the MMU on
	// from a page the new map leaves out, with a prefetched JMP to get away.
	// At $32A, $332 and $6D3-$6FC, a bit field in memory is read and written
	// with only the bytes it covers, not always four. The IIe card's driver uses
	// BFINS on card registers, and the next ones along must not be touched.
	mc68030_top #(
`ifdef VERILATOR   // simulation runs in verilator/, Quartus in the project folder
		.DECODE_HEX ("../rtl/cpu/mc68030/rom/mc68030_decode.memh"),
		.UCODE_HEX  ("../rtl/cpu/mc68030_lcii_ucode.memh"),
`else
		.UCODE_HEX  ("rtl/cpu/mc68030_lcii_ucode.memh"),
`endif
		.CPU_MODEL  (2)
	) cpu (
		.clk_80       (clk),
		.clk_40       (clk_cpu),
		.ce           (1'b1),
		.reset_n_i    (~reset_q),
		.reset_n_oe   (reset_oe),
		.a            (addr),
		.fc           (fc),
		.siz          (siz),
		.rw           (rw_n),
		.rmc_n        (),
		.as_n         (as_n),
		.ds_n         (),
		.dben_n       (),
		.ecs_n        (),
		.ocs_n        (ocs_n),
		.ciout_n      (),
		.cbreq_n      (),
		.bus_oe       (),
		.d_o          (cpu_do),
		.d_oe         (),
		.d_i          ({din, din}),
		.dsack0_n     (1'b1),          // DSACK1 alone: a 16-bit port
		.dsack1_n     (~ready),
		.sterm_n      (1'b1),
		.berr_n       (~berr),
		.halt_n       (1'b1),
		.avec_n       (~(iack && !as_n)),
		.ciin_n       (cacheable),
		.cback_n      (1'b1),
		.br_n         (1'b1),
		.bg_n         (),
		.bgack_n      (1'b1),
		.ipl_n        (ipl_q),
		.ipend_n      (),
		.cdis_n       (1'b1),
		.mmudis_n     (1'b1),
		.refill_n     (),
		.status_n     (),
		.snoop_we     (1'b0),          // nothing else writes Mac RAM
		.snoop_addr   (32'd0),
		.dbg_pc       (),
		.dbg_sr       (),
		.dbg_halted   (),
		.retire_valid (),
		.retire_pc    (),
		.retire_ir    (),
		.retire_sr    (),
		.retire_regs  ()
	);

	// ------------------------------------------------------------------
	// Strobes and data
	// ------------------------------------------------------------------
	// Write strobes go out with AS, ahead of the CPU's DS: sdram.v takes the
	// byte enables with the request. The data is already on the pins.
	assign uds_n    = as_n | addr[0];
	assign lds_n    = as_n | (~addr[0] & (siz == 2'b01));
	assign dout     = cpu_do[31:16];
	assign reset_n  = ~reset_oe;
	assign busstate = !rw_n ? 2'b11 : (fc[1:0] == 2'b10) ? 2'b00 : 2'b10;

	// OCS marks an operand's first bus cycle, one clk before AS.
	logic long_q;
	initial long_q = 1'b0;
	always @(posedge clk) if (!ocs_n) long_q <= (siz == 2'b00);
	assign longword = long_q;

	// ------------------------------------------------------------------
	// E clock and VMA, one E count every four clk
	// ------------------------------------------------------------------
	logic [3:0] e_cnt;
	logic       e_en, vpa_q, vma_q, vpa_done;
	initial begin
		e_cnt    = 4'd0;
		e_en     = 1'b1;
		vpa_q    = 1'b1;
		vma_q    = 1'b1;
		vpa_done = 1'b0;
	end
	wire vpa_ready = !vma_q && !as_n && (e_cnt == 4'd8) && e_en && phi2;

	always @(posedge clk) begin
		if (reset) begin
			e_cnt    <= 4'd0;
			e_en     <= 1'b1;
			vpa_q    <= 1'b1;
			vma_q    <= 1'b1;
			vpa_done <= 1'b0;
		end else begin
			if (phi1) begin
				vpa_q <= vpa_n;
				e_en  <= !e_en;
			end
			if (phi2 && e_en) e_cnt <= (e_cnt == 4'd9) ? 4'd0 : e_cnt + 4'd1;

			if (as_n) begin
				vma_q    <= 1'b1;
				vpa_done <= 1'b0;
			end else begin
				if (phi2 && e_en && !vpa_q && (e_cnt == 4'd3)) vma_q <= 1'b0;
				if (vpa_ready) vpa_done <= 1'b1;
			end
		end
	end

	assign vma_n      = vma_q;
	assign E_PosClkEn = phi2 && e_en && (e_cnt == 4'd5);
	assign E_NegClkEn = phi2 && e_en && (e_cnt == 4'd9);

	// Interrupt acknowledges end on AVEC, not on E.
	assign ready = !as_n && !iack && (!dtack_n || vpa_ready || vpa_done);

endmodule
