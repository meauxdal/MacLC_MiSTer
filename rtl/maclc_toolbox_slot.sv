module maclc_toolbox_slot (
	input         clk,
	input         mounted, readonly,
	output [31:0] lba,
	output        rd, wr,
	input         ack,
	output [15:0] buff_din,

	output        tb_mounted,
	input  [31:0] tb_lba,
	input         tb_rd, tb_wr,
	output        tb_ack,
	input  [15:0] tb_buff_din,

	output        cdtb_mounted,
	input  [31:0] cdtb_lba,
	input         cdtb_rd, cdtb_wr,
	output        cdtb_ack,
	input  [15:0] cdtb_buff_din,
	output reg    ext_floppy_ready = 1'b0
);

	// Legacy Main announces file transfer read-only and owns slot 5.
	// A writable slot 3 announcement hands slot 5 back to the floppy.
	assign tb_mounted = mounted && readonly;
	assign cdtb_mounted = mounted && !readonly;
	always @(posedge clk)
		if (cdtb_mounted) ext_floppy_ready <= 1'b1;

	// Targets drop rd/wr on the first ack cycle. Keep the buffer and
	// ack routed to the same target through the end of the block.
	reg busy = 1'b0;
	reg changer = 1'b0;
	wire file_req = tb_rd || tb_wr;
	wire cd_req = cdtb_rd || cdtb_wr;
	always @(posedge clk) begin
		if (!ack) begin
			if (!busy) begin
				busy <= file_req || cd_req;
				changer <= !file_req && cd_req;
			end else if (!(changer ? cd_req : file_req))
				busy <= 1'b0;
		end
	end

	assign lba = changer ? (cdtb_lba | 32'h80000000) : tb_lba;
	assign rd = busy && (changer ? cdtb_rd : tb_rd);
	assign wr = busy && (changer ? cdtb_wr : tb_wr);
	assign buff_din = changer ? cdtb_buff_din : tb_buff_din;
	assign tb_ack = busy && !changer && ack;
	assign cdtb_ack = busy && changer && ack;
endmodule
