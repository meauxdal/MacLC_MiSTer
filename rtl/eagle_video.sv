// Macintosh Classic II Developer Note, Fig. 1-2. One dot per 15.6672 MHz clock.
module eagle_video #(
	parameter MISTER_SYNC = 1'b0
) (
	input clk_sys,
	input [13:0] waddr,
	input [15:0] wdata,
	input [1:0] be,
	input we,
	input clk_pix,
	input reset,
	output hblank, vblank,
	output hsync_n, vsync_n,
	output white
);
	reg [9:0] x;
	reg [8:0] y;
	always @(posedge clk_pix) begin
		if (reset) begin
			x <= 0;
			y <= 0;
		end else if (x == 703) begin
			x <= 0;
			y <= (y == 369) ? 9'd0 : y + 1'd1;
		end else x <= x + 1'd1;
	end

	assign hblank = x < 192;
	assign vblank = y < 28;
	// The compact CRT drive overlaps active pixels. Keep MiSTer HS inside blanking.
	assign hsync_n = x < 14 || x >= (MISTER_SYNC ? 78 : 302);
	assign vsync_n = y >= 4;

	// Port B registers the word one dot before its first pixel.
	wire [8:0] row = y - 9'd28;
	wire [9:0] col = x - 10'd191;
	wire [13:0] raddr = !vblank && x >= 191 && x < 703 ?
	                    {row, col[8:4]} : 14'd0;
	wire [15:0] pixels;
	vram_bram #(.DEPTH(342*32), .AW(14)) screen (
		.a_clk(clk_sys), .a_addr(waddr), .a_din(wdata), .a_be(be),
		.a_we(we), .a_dout(),
		.b_clk(clk_pix), .b_addr(raddr), .b_dout(pixels)
	);
	assign white = !hblank && !vblank && !pixels[~x[3:0]];
endmodule
