// One 3.5" floppy drive's image: hps_io slot, SDRAM copy, geometry and the
// media-change timing. The drive mechanism itself is floppy.v.
module floppy_slot
#(
	parameter [23:0] BASE_WORD    = 24'h600000,   // SDRAM word address
	parameter [63:0] REGION_WORDS = 64'h200000,
	// How long the drive reads empty after a mount: 2.06 s at clk_sys. It must
	// outlast the Sony driver's media poll (about 0.8 s), or the guest keeps
	// the old disk's catalog over the new disk's data.
	parameter [25:0] EMPTY_CY     = 26'h3FFFFFF
)
(
	input             clk,
	input             reset,

	// hps_io block device
	input             img_mounted,
	input      [63:0] img_size,
	input             img_readonly,
	input             write_enable,  // the OSD's Floppy write, live
	output     [31:0] sd_lba,
	output            sd_rd,
	output            sd_wr,
	input             sd_ack,
	input      [12:0] sd_buff_addr,
	input      [15:0] sd_buff_dout,
	input             sd_buff_wr,
	output     [15:0] sd_buff_din,

	// image load, to the SDRAM download port
	output     [23:0] ldr_addr,
	output     [15:0] ldr_data,
	output            ldr_req,
	input             ldr_ack,

	// write-back reads, from the SDRAM native port
	output            mem_req,
	output     [23:0] mem_addr,
	input             mem_ack,
	input      [15:0] mem_dout,

	// from the drive
	input             commit_done,   // a written sector reached SDRAM
	input      [21:0] commit_addr,
	input             eject,

	// to the drive
	output reg        inserted,
	output reg        double_sided,  // the FILE is 800K
	output            media_ds,      // the MEDIUM's own sidedness
	output reg        mfm,           // 720K or 1.44 MB
	output reg        hd,            // 1.44 MB
	output            tags,
	output     [22:0] moof_bytes,
	output            write_protect
);

	wire        loading, done, dc42, moof, moof_hd, readonly;
	wire [63:0] size;            // payload, DC42 header removed
	wire  [7:0] dc42_fmt;        // 0=400K 1=800K 2=720K 3=1440K
	wire [31:0] ldr_lba, sdw_lba;
	wire        sdw_wr;
	wire  [5:0] hdr_addr;
	wire [15:0] hdr_data;

	floppy_loader #(.REGION_WORDS(REGION_WORDS)) loader
	(
		.clk_sys(clk), .reset(reset),
		.img_mounted(img_mounted), .img_size(img_size), .img_readonly(img_readonly),
		.sd_lba(ldr_lba), .sd_rd(sd_rd), .sd_ack(sd_ack),
		.sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_wr(sd_buff_wr),
		.base_addr(BASE_WORD),
		.wr_addr(ldr_addr), .wr_data(ldr_data), .wr_req(ldr_req), .wr_ack(ldr_ack),
		.loading(loading), .done(done), .size(size),
		.readonly(readonly), .raw_img(),
		.is_dc42(dc42), .has_tags(tags), .is_moof(moof), .moof_hd(moof_hd),
		.media_ds(media_ds),
		.hdr_addr(hdr_addr), .hdr_data(hdr_data), .dc42_fmt(dc42_fmt)
	);

	assign moof_bytes = moof ? size[22:0] : 23'd0;
	assign write_protect = readonly || !write_enable;

	// The guest's eject triggers the DC42 checksum rewrite. It is the last
	// chance: an OSD unmount has already taken the file away.
	reg eject_d;
	always @(posedge clk) eject_d <= eject;

	// Whole blocks in the FILE, and whether a partial one follows (always, for
	// DC42). Main clips a write to the file's end, so the tail is writable.
	wire [63:0] file_bytes = size + (dc42 ? 64'd84 : 64'd0);

	// The drive refuses what write_protect forbids. This looks at the image's
	// own flag only, so a sector written just before Floppy write goes Off
	// still reaches the card.
	floppy_sd_writer writer
	(
		.clk(clk), .reset(reset), .img_mounted(img_mounted),
		.commit_done(commit_done), .commit_addr(commit_addr),
		.write_ok(~readonly), .loader_busy(loading), .dc42(dc42),
		.flush_req(eject && !eject_d),
		.file_blocks(file_bytes[21:9]), .file_tail(|file_bytes[8:0]),
		.img_base(BASE_WORD), .hdr_addr(hdr_addr), .hdr_data(hdr_data),
		.mem_req(mem_req), .mem_addr(mem_addr), .mem_ack(mem_ack), .mem_dout(mem_dout),
		.sd_lba(sdw_lba), .sd_wr(sdw_wr), .sd_ack(sd_ack),
		.sd_buff_addr_i(sd_buff_addr), .sd_buff_din(sd_buff_din),
		.busy()
	);

	// The loader owns the slot while it streams. sd_ack is shared per slot, so
	// a writer left running would be walked forward by the loader's acks.
	assign sd_lba = loading ? ldr_lba : sdw_lba;
	assign sd_wr  = !loading && sdw_wr;

	// A disk change must reach the guest as a transition: empty, then disk.
	// Clearing the geometry at the mount also leaves the drive empty if the
	// new file is not a known size.
	reg        single_sided;
	reg [25:0] empty_cy;

	always @(posedge clk) begin
		// Registered: it reaches the SDRAM controller's start decision.
		inserted <= !loading && !img_mounted && !eject && (empty_cy == EMPTY_CY) &&
		            (double_sided || single_sided || mfm);

		if (img_mounted || loading)    empty_cy <= 26'd0;
		else if (empty_cy != EMPTY_CY) empty_cy <= empty_cy + 26'd1;

		if (done) begin
			// Raw images go by size, DC42 by its format byte: tags trail the
			// data, so a tagged DC42 payload matches no size.
			double_sided <= moof ? (media_ds && !moof_hd) :
			                dc42 ? (dc42_fmt == 8'd1) : (size == 64'd819200);
			single_sided <= moof ? !media_ds :
			                dc42 ? (dc42_fmt == 8'd0) : (size == 64'd409600);
			mfm          <= moof ? moof_hd :
			                dc42 ? (dc42_fmt == 8'd2 || dc42_fmt == 8'd3) :
			                       (size == 64'd737280 || size == 64'd1474560);
			hd           <= moof ? moof_hd :
			                dc42 ? (dc42_fmt == 8'd3) : (size == 64'd1474560);
		end
		if (img_mounted || eject) begin
			double_sided <= 1'b0;
			single_sided <= 1'b0;
			mfm          <= 1'b0;
			hd           <= 1'b0;
		end
	end

endmodule
