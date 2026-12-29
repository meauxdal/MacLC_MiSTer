/* tb_floppy_two.sv - both 3.5" drives at once, on the real memory path.
 *
 *   swim.v (EXT_DRIVE=1) + floppy_slot x2 + floppy_dl_arb + eth_port_arb +
 *   addrController_top's floppy windows + sdram.v on a 32 MB chip model,
 *   with random CPU traffic in the low RAM that disk 2's address would alias
 *   if any stage dropped address bit 23.
 *
 * Always checked: every fetched disk byte against the chip, every CPU read
 * against its golden copy, and the controller idle as each window opens (late
 * data would be the other drive's). After each step: both SDRAM images and both files.
 *
 *   T1  mount disk 2 while disk 1 is loading
 *   T2  write to each drive; the other disk must not change
 *   T3  alternate drives with both write-back queues busy
 *   T4  write to drive 1 while disk 2 reloads
 *   T5  a read-only disk 2 refuses writes, drive 1 still takes them
 *   T6  ejecting disk 2 leaves disk 1 in, and the reverse
 *   T7  the Floppy write option, changed with both disks in: Off refuses
 *       writes on both drives, On takes them again, and Off in the middle of
 *       a sector lets that sector finish and reach the file
 *   +mfm: 1.44 MB disks instead. Write a sector on each drive the way the
 *   driver saves a file (find its ID field, then write the data field), then
 *   read sectors back from both. Then the option Off, and a read-only disk:
 *   neither SDRAM nor the file may change.
 *   +moof: 800K MOOF disks, and +moofhd: 1.44 MB ones. Write a sector the
 *   way the driver does and look for exactly those cells, unbroken, in the
 *   file's bitstream, with every other bit of the file as it was. Then read
 *   it back. Covers a write across the end of a track, a blank track, the
 *   option Off, a disk captured locked, and a file of exactly 4 MiB.
 *
 * Build + run (Verilator 5.x, from verilator/, in WSL):
 *   verilator --binary -j 0 -O3 -Wno-fatal -Wno-lint -Wno-MULTIDRIVEN \
 *     --timescale 1ns/1ps +define+SIMULATION +define+TB_NO_TRISTATE -I../rtl \
 *     --Mdir obj_two --top-module tb_floppy_two tb_floppy_two.sv \
 *     altddio_out_stub.v ../rtl/sdram.v ../rtl/addrController_top.v \
 *     ../rtl/addrDecoder.v ../rtl/swim.v ../rtl/floppy.v ../rtl/floppy_moof.v \
 *     ../rtl/mfm_track_encoder.v ../rtl/floppy_track_encoder.v \
 *     ../rtl/floppy_track_decoder.v ../rtl/mfm_write_decoder.v \
 *     ../rtl/floppy_sd.v ../rtl/floppy_slot.sv ../rtl/dc42_header.v
 * PASS criterion: last line "RESULT: PASS".
 */
`timescale 1ns/1ps

module tb_floppy_two;

// clk_sys is clk_mem / 2 with coincident edges, as in the core
reg clk64 = 0, clk = 0;
always begin
	clk64 = 1; clk = 1; #7.8 clk64 = 0; #7.8;
	clk64 = 1; clk = 0; #7.8 clk64 = 0; #7.8;
end

reg _reset = 0, pll_locked = 0;
integer errors = 0;
integer seed = 32'h51a7e5;
integer i;

integer FBYTES = 819200, FWORDS = 409600;
reg [15:0] fm   [0:1][0:2097151];     // the files, hps_io order {odd,even}
reg  [7:0] gold [0:1][0:4194303];     // what they should hold
function [23:0] base_of(input integer d); base_of = d ? 24'h800000 : 24'h600000; endfunction

// ------------------------------------------------------------ the two slots
reg   [1:0] img_mounted = 0;
reg  [63:0] img_size = 0;
reg         img_readonly = 0;
reg         write_enable = 1;        // the OSD's Floppy write
reg   [1:0] sd_ack = 0;
reg  [12:0] sd_buff_addr = 0;
reg  [15:0] sd_buff_dout = 0;
reg         sd_buff_wr = 0;
wire [31:0] sd_lba[2];
wire  [1:0] sd_rd, sd_wr;
wire [15:0] sd_buff_din[2];

wire  [1:0] ldr_req, ldr_ack, wc_req, wc_ack, wc_done, rd_req, rd_ack;
wire [47:0] ldr_addr, wc_waddr;
wire [31:0] ldr_data;
wire [21:0] wc_addr[2], wc_commit_addr[2];
wire [15:0] wc_data[2];
wire [23:0] rd_addr[2];
wire [15:0] rd_dout;
wire  [1:0] dsk_ins, dsk_800k, dsk_mfm, dsk_hd, dsk_tags, dsk_media_ds, dsk_wp, diskEject;
wire [45:0] dsk_moof_bytes;

genvar fd;
generate for (fd = 0; fd < 2; fd = fd + 1) begin : drive
	localparam [23:0] BASE = fd ? 24'h800000 : 24'h600000;
	assign wc_waddr[24*fd +: 24] = BASE + {3'd0, wc_addr[fd][21:1]};
	floppy_slot #(.BASE_WORD(BASE), .EMPTY_CY(26'd2000)) slot (
		.clk(clk), .reset(!pll_locked),
		.img_mounted(img_mounted[fd]), .img_size(img_size), .img_readonly(img_readonly),
		.write_enable(write_enable),
		.sd_lba(sd_lba[fd]), .sd_rd(sd_rd[fd]), .sd_wr(sd_wr[fd]), .sd_ack(sd_ack[fd]),
		.sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_wr(sd_buff_wr),
		.sd_buff_din(sd_buff_din[fd]),
		.ldr_addr(ldr_addr[24*fd +: 24]), .ldr_data(ldr_data[16*fd +: 16]),
		.ldr_req(ldr_req[fd]), .ldr_ack(ldr_ack[fd]),
		.mem_req(rd_req[fd]), .mem_addr(rd_addr[fd]), .mem_ack(rd_ack[fd]), .mem_dout(rd_dout),
		.commit_done(wc_done[fd]), .commit_addr(wc_commit_addr[fd]), .eject(diskEject[fd]),
		.inserted(dsk_ins[fd]), .double_sided(dsk_800k[fd]), .media_ds(dsk_media_ds[fd]),
		.mfm(dsk_mfm[fd]), .hd(dsk_hd[fd]), .tags(dsk_tags[fd]),
		.moof_bytes(dsk_moof_bytes[23*fd +: 23]), .write_protect(dsk_wp[fd])
	);
end endgenerate

wire        dl_req, dl_ack;
wire [23:0] dl_addr;
wire [15:0] dl_data;
floppy_dl_arb dl_arb (
	.clk(clk), .reset(!pll_locked), .hold(1'b0),
	.req({wc_req, ldr_req}), .addr({wc_waddr, ldr_addr}),
	.data({wc_data[1], wc_data[0], ldr_data}), .ack({wc_ack, ldr_ack}),
	.m_req(dl_req), .m_addr(dl_addr), .m_data(dl_data), .m_ack(dl_ack)
);

wire        m_req, m_we, m_ack;
wire [23:0] m_addr;
wire [15:0] m_din, m_dout;
eth_port_arb rd_arb (
	.clk(clk), .reset(!pll_locked),
	.a_req(rd_req[0]), .a_we(1'b0), .a_addr(rd_addr[0]), .a_din(16'd0),
	.a_ack(rd_ack[0]), .a_dout(rd_dout),
	.b_req(rd_req[1]), .b_we(1'b0), .b_addr(rd_addr[1]), .b_din(16'd0),
	.b_ack(rd_ack[1]), .b_dout(),
	.m_req(m_req), .m_we(m_we), .m_addr(m_addr), .m_din(m_din),
	.m_ack(m_ack), .m_dout(m_dout)
);

// ------------------------------------------------- fetch windows, as MacLC.sv
wire        clk8, cep, cen, dio_slot, flp_guard;
wire [23:0] memoryAddr;
wire [21:0] dskReadAddrInt, dskReadAddrExt;
wire        dskReadAckInt, dskReadAckExt;
addrController_top ac (
	.clk(clk), .clk8(clk8), .clk8_en_p(cep), .clk8_en_n(cen),
	.ram_config(8'd0), .ram_config_phys(8'd0), .ram_configured(1'b0),
	._cpuReset(1'b0), .cpuAddr(32'd0), ._cpuUDS(1'b1), ._cpuLDS(1'b1),
	._cpuRW(1'b1), ._cpuAS(1'b1), .cpuFC(3'd0), .pds_claim(1'b0),
	.memoryAddr(memoryAddr), .dioBusControl(dio_slot), .flp_guard(flp_guard),
	.cpu_wr_ack(1'b0), .flp_present(dsk_ins), .dio_download(1'b0),
	.words_per_line(11'd0),
	.dskReadAddrInt(dskReadAddrInt), .dskReadAckInt(dskReadAckInt),
	.dskReadAddrExt(dskReadAddrExt), .dskReadAckExt(dskReadAckExt)
);
wire flp_win = dskReadAckInt || dskReadAckExt;

// --------------------------------------------- random CPU traffic, low 64K
reg         cpu_oe = 0, cpu_we = 0;
reg  [15:0] cpu_a = 0, cpu_d = 0;
reg  [15:0] ram_gold [0:65535];
wire        cpu_done;
wire [15:0] cpu_dout;
integer     cpu_reads = 0, cpu_errs = 0, cseed = 77;
reg         cpu_run = 0;
always @(posedge clk) begin : cpu
	integer q;
	if (cpu_run) begin
		cpu_a <= $random(cseed);
		if ($random(cseed) & 1) begin
			q = $random(cseed); cpu_d <= q[15:0]; cpu_we <= 1;
			@(posedge clk);
			while (!cpu_done) @(posedge clk);
			ram_gold[cpu_a] = cpu_d;
			repeat (3) @(posedge clk);
			cpu_we <= 0;
		end else begin
			cpu_oe <= 1;
			@(posedge clk);
			while (!cpu_done) @(posedge clk);
			repeat (2) @(posedge clk);
			cpu_reads = cpu_reads + 1;
			if (cpu_dout !== ram_gold[cpu_a]) begin
				cpu_errs = cpu_errs + 1;
				if (cpu_errs <= 5) $display("FAIL: CPU read %h = %h, expected %h", cpu_a, cpu_dout, ram_gold[cpu_a]);
			end
			@(posedge clk);
			cpu_oe <= 0;
		end
		repeat (4 + ({$random(cseed)} % 6)) @(posedge clk);
	end
end

// -------------------------------- request registers and controller, MacLC.sv
reg         flpguard_q = 0, dlreq_q = 0, dlslot_q = 0, oe_q = 0, we_q = 0, dskodd_q = 0;
reg  [23:0] addr_q = 0, dladdr_q = 0;
reg  [15:0] din_q = 0, dldin_q = 0;
always @(posedge clk) begin
	addr_q     <= flp_win ? memoryAddr : {8'd0, cpu_a};
	din_q      <= cpu_d;
	oe_q       <= cpu_oe;
	we_q       <= cpu_we;
	flpguard_q <= flp_guard;
	dlreq_q    <= dl_req;
	dlslot_q   <= dio_slot;
	dladdr_q   <= dl_addr;
	dldin_q    <= dl_data;
	dskodd_q   <= dskReadAckExt ? dskReadAddrExt[0] : dskReadAddrInt[0];
end

wire        sd_cs, sd_we_n, sd_ras, sd_cas, memory_ready;
wire [12:0] sd_addr;
wire  [1:0] sd_dqm, sd_ba;
wire [15:0] sd_data_o, flp_dout;
reg  [15:0] sd_data_i = 0;
sdram ctl (
	.sd_clk(), .sd_data(sd_data_o), .sd_data_in(sd_data_i),
	.sd_addr(sd_addr), .sd_dqm(sd_dqm), .sd_ba(sd_ba),
	.sd_cs(sd_cs), .sd_we(sd_we_n), .sd_ras(sd_ras), .sd_cas(sd_cas),
	.memory_ready(memory_ready), .init(!pll_locked), .clk_64(clk64), .clk_8(clk8),
	.din(din_q), .dout(flp_dout), .addr(addr_q), .ds(2'b11), .oe(oe_q), .we(we_q),
	.flp_win(flp_win), .flp_addr(memoryAddr), .flp_guard(flp_guard || flpguard_q),
	.dl_req(dlreq_q), .dl_slot(dlslot_q), .dl_addr(dladdr_q), .dl_din(dldin_q), .dl_ack(dl_ack),
	.cpu_done(cpu_done), .cpu_dout(cpu_dout),
	.eth_req(m_req), .eth_we(m_we), .eth_addr(m_addr), .eth_din(m_din),
	.eth_ack(m_ack), .eth_dout(m_dout)
);

// 32 MB chip: 4 banks x 8192 rows x 512 columns, indexed by word address
reg [15:0] mem [0:16777215];
reg [12:0] chip_row [0:3];
reg [23:0] rd_word;
reg  [1:0] rd_lat = 0;
wire [23:0] chip_a = {chip_row[sd_ba][12], sd_addr[8], sd_ba, chip_row[sd_ba][11:0], sd_addr[7:0]};
always @(posedge clk64) begin
	case ({sd_cs, sd_ras, sd_cas, sd_we_n})
		4'b0011: chip_row[sd_ba] <= sd_addr;
		4'b0101: begin rd_word <= chip_a; rd_lat <= 2'd2; end
		4'b0100: begin
			if (!sd_dqm[1]) mem[chip_a][15:8] <= sd_data_o[15:8];
			if (!sd_dqm[0]) mem[chip_a][7:0]  <= sd_data_o[7:0];
		end
		default: ;
	endcase
	if (rd_lat != 0) begin
		rd_lat <= rd_lat - 2'd1;
		if (rd_lat == 2'd1) sd_data_i <= mem[rd_word];
	end
end

// ------------------------------------------------- the guest-facing SWIM
reg        selectSWIM = 0, _cpuRW = 1, _cpuUDS = 1, SEL = 0;
reg [15:0] dataIn = 0;
reg [3:0]  cpuAddrRegHi = 0;
wire [15:0] dataOut;
wire  [7:0] dskReadData = dskodd_q ? flp_dout[7:0] : flp_dout[15:8];

swim #(.EXT_DRIVE(1), .WR_QUIET(24'd2000)) dut (
	.clk(clk), .cep(cep), .cen(cen), ._reset(_reset),
	.selectSWIM(selectSWIM), ._cpuRW(_cpuRW), ._cpuUDS(_cpuUDS),
	.dataIn(dataIn), .cpuAddrRegHi(cpuAddrRegHi), .SEL(SEL),
	.driveSel(1'b1), .dataOut(dataOut),
	.insertDisk(dsk_ins), .writeProtect(dsk_wp),
	.wrSdAddr(wc_addr[0]), .wrSdData(wc_data[0]), .wrSdReq(wc_req[0]), .wrSdAck(wc_ack[0]),
	.wrCommitDone(wc_done[0]), .wrCommitAddr(wc_commit_addr[0]),
	.wrSdAddrExt(wc_addr[1]), .wrSdDataExt(wc_data[1]), .wrSdReqExt(wc_req[1]), .wrSdAckExt(wc_ack[1]),
	.wrCommitDoneExt(wc_done[1]), .wrCommitAddrExt(wc_commit_addr[1]),
	.diskSides(dsk_800k), .diskTags(dsk_tags), .diskMoofBytes(dsk_moof_bytes),
	.mediaSides(dsk_media_ds), .diskMFM(dsk_mfm), .diskHD(dsk_hd), .diskEject(diskEject),
	.dskReadAddrInt(dskReadAddrInt), .dskReadAckInt(dskReadAckInt),
	.dskReadAddrExt(dskReadAddrExt), .dskReadAckExt(dskReadAckExt),
	.dskReadData(dskReadData)
);

// ---------------------------------- every byte a drive latches, vs the chip
integer fetches[2], fetch_errs = 0;
task check_fetch(input integer d, input [21:0] a, input [21:0] a_old, input [7:0] got);
	reg [15:0] wd;
begin
	wd = mem[base_of(d) + a[21:1]];
	if (a === a_old) begin                   // address held for the whole fetch
		fetches[d] = fetches[d] + 1;
		if (got !== (a[0] ? wd[7:0] : wd[15:8])) begin
			fetch_errs = fetch_errs + 1;
			if (fetch_errs <= 5) $display("FAIL: drive %0d fetch at %h = %h, chip has %h", d + 1, a, got, wd);
		end
	end
end
endtask
reg [21:0] ia[0:7], ea[0:7];
always @(posedge clk) begin : fetch_chk
	integer k;
	if (cep && dut.floppyInt.dskReadAckD && dsk_ins[0]) check_fetch(0, dskReadAddrInt, ia[7], dskReadData);
	if (cep && dut.ext.floppyExt.dskReadAckD && dsk_ins[1]) check_fetch(1, dskReadAddrExt, ea[7], dskReadData);
	for (k = 7; k > 0; k = k - 1) begin ia[k] <= ia[k-1]; ea[k] <= ea[k-1]; end
	ia[0] <= dskReadAddrInt; ea[0] <= dskReadAddrExt;
end

// a window must find the controller idle, or its data misses the drive's latch
integer windows = 0, late = 0;
reg     win_d = 0;
always @(posedge clk64) begin
	win_d <= flp_win;
	if (flp_win && !win_d) begin
		windows <= windows + 1;
		if (ctl.seq_busy || ctl.ref_busy) late <= late + 1;
	end
end

// ------------------------------- hps_io: one transfer at a time, shared bus
reg     hps_busy = 0;
integer file_wr[2];
always @(posedge clk) begin : hps
	integer k, d, lba;
	reg     wr;
	if (|{sd_rd, sd_wr}) begin
		hps_busy = 1;
		d = {$random(seed)} % 2;
		if (!sd_rd[d] && !sd_wr[d]) d = 1 - d;
		wr  = !sd_rd[d];
		lba = sd_lba[d];
		repeat (5 + ({$random(seed)} % 30)) @(posedge clk);
		sd_ack[d] <= 1;
		repeat (3) @(posedge clk);
		for (k = 0; k < 256; k = k + 1) begin
			sd_buff_addr <= k;
			if (!wr) begin sd_buff_dout <= fm[d][lba*256 + k]; sd_buff_wr <= 1; end
			@(posedge clk);
			sd_buff_wr <= 0;
			repeat (3) @(posedge clk);
			if (wr) fm[d][lba*256 + k] = sd_buff_din[d];
		end
		if (wr) file_wr[d] = file_wr[d] + 1;
		repeat (3) @(posedge clk);
		sd_ack[d] <= 0;
		repeat (4) @(posedge clk);
		hps_busy = 0;
	end
end

// ------------------------------------------------------------ CPU-side SWIM
integer acclen = 40, pollgap = 40;
task swim_wr(input [3:0] a, input [7:0] d);
begin
	@(posedge clk);
	cpuAddrRegHi <= a; dataIn <= {8'h00, d}; _cpuRW <= 1'b0;
	selectSWIM <= 1'b1; _cpuUDS <= 1'b0;
	repeat (acclen) @(posedge clk);
	selectSWIM <= 1'b0; _cpuUDS <= 1'b1; _cpuRW <= 1'b1;
	repeat (10) @(posedge clk);
end
endtask

task swim_rd(input [3:0] a, output [7:0] d);
begin
	@(posedge clk);
	cpuAddrRegHi <= a; _cpuRW <= 1'b1;
	selectSWIM <= 1'b1; _cpuUDS <= 1'b0;
	repeat (acclen) @(posedge clk);
	d = dataOut[15:8];
	selectSWIM <= 1'b0; _cpuUDS <= 1'b1;
	repeat (4) @(posedge clk);
	repeat (pollgap) @(posedge clk);
end
endtask

task drive_wr(input rca1, input rca0, input dat);
begin
	swim_wr(rca1 ? 4'd3 : 4'd2, 8'h00);
	swim_wr(rca0 ? 4'd1 : 4'd0, 8'h00);
	swim_wr(dat  ? 4'd5 : 4'd4, 8'h00);
	swim_wr(4'd7, 8'h00);
	swim_wr(4'd6, 8'h00);
	repeat (200) @(posedge clk);
end
endtask


integer drv = 0;
integer cur_track[2];

task sel_drive(input integer d);
begin
	swim_wr(d ? 4'd11 : 4'd10, 8'h00);
	drv = d;
	repeat (100) @(posedge clk);
end
endtask

task park_head(input side);
begin
	swim_wr(4'd2, 8'h00);
	swim_wr(4'd0, 8'h00);
	SEL = side;
	swim_wr(4'd5, 8'h00);
	repeat (100) @(posedge clk);
end
endtask

// step the selected drive; the other one must not move
task seek(input integer t, input side);
	integer n;
	reg [6:0] other, now;
begin
	other = drv ? dut.floppyInt.driveTrack : dut.ext.floppyExt.driveTrack;
	SEL = 1'b0;
	swim_wr(4'd4, 8'h00);
	if (t != cur_track[drv]) begin
		drive_wr(1'b0, 1'b0, t < cur_track[drv]);
		n = (t > cur_track[drv]) ? t - cur_track[drv] : cur_track[drv] - t;
		repeat (n) drive_wr(1'b0, 1'b1, 1'b0);
	end
	cur_track[drv] = t;
	park_head(side);
	now = drv ? dut.ext.floppyExt.driveTrack : dut.floppyInt.driveTrack;
	if (now !== t[6:0]) begin errors = errors + 1; $display("FAIL: drive %0d at track %0d, wanted %0d", drv + 1, now, t); end
	now = drv ? dut.floppyInt.driveTrack : dut.ext.floppyExt.driveTrack;
	if (now !== other) begin errors = errors + 1; $display("FAIL: stepping drive %0d moved the other one", drv + 1); end
end
endtask

// ------------------------------------------------------- independent layout
function integer spt_of(input integer c);
	spt_of = (c < 16) ? 12 : (c < 32) ? 11 : (c < 48) ? 10 : (c < 64) ? 9 : 8;
endfunction
function integer blk_of(input integer c, input integer s, input integer n);
	integer k, b;
begin
	b = 0;
	for (k = 0; k < c; k = k + 1) b = b + 2 * spt_of(k);
	blk_of = b + s * spt_of(c) + n;
end
endfunction

// ------------------------------------------------------- GCR data-field encoder
reg [7:0] gt [0:63];
reg [7:0] pay [0:511];
reg [7:0] encb [0:1023];
integer   encn;

task enc_push(input [7:0] b);
begin encb[encn] = b; encn = encn + 1; end
endtask

task build_field(input integer n);
	integer g, nb, q;
	reg [7:0] c1, c2, c3, rc, d0, d1, d2, dec0, dec1, dec2;
	reg [8:0] s3, s2;
	reg [7:0] c3n, c2n, c1n;
	reg [5:0] tops;
begin
	encn = 0;
	for (q = 0; q < 4; q = q + 1) enc_push(8'hFF);
	enc_push(8'hD5); enc_push(8'hAA); enc_push(8'hAD);
	enc_push(gt[n[5:0]]);
	c1 = 0; c2 = 0; c3 = 0;
	for (g = 0; g < 175; g = g + 1) begin
		nb = (g == 174) ? 2 : 3;
		q  = g * 3;                       // payload index into tag(12)+data(512)
		d0 = (q     < 12) ? 8'h00 : pay[q - 12];
		d1 = (q + 1 < 12) ? 8'h00 : pay[q + 1 - 12];
		d2 = (q + 2 < 12) ? 8'h00 : pay[q + 2 - 12];
		rc   = {c1[6:0], c1[7]};
		dec0 = d0 ^ rc;
		s3   = {1'b0, c3} + {1'b0, d0} + {8'd0, c1[7]};
		c3n  = s3[7:0];
		dec1 = d1 ^ c3n;
		s2   = {1'b0, c2} + {1'b0, d1} + {8'd0, s3[8]};
		c2n  = s2[7:0];
		if (nb == 3) begin
			dec2 = d2 ^ c2n;
			c1n  = rc + d2 + {7'd0, s2[8]};
		end else begin
			dec2 = 8'h00;
			c1n  = rc;
		end
		tops = {dec0[7:6], dec1[7:6], dec2[7:6]};
		enc_push(gt[tops]);
		enc_push(gt[dec0[5:0]]);
		enc_push(gt[dec1[5:0]]);
		if (nb == 3) enc_push(gt[dec2[5:0]]);
		c1 = c1n; c2 = c2n; c3 = c3n;
	end
	enc_push(gt[{c3[7:6], c2[7:6], c1[7:6]}]);
	enc_push(gt[c3[5:0]]);
	enc_push(gt[c2[5:0]]);
	enc_push(gt[c1[5:0]]);
	enc_push(8'hDE); enc_push(8'hAA); enc_push(8'hFF);
end
endtask

reg [7:0] hs;
task iwm_put(input [7:0] b);
	integer g;
begin
	g = 0; hs = 0;
	while (!hs[7] && g < 4000) begin swim_rd(4'd12, hs); g = g + 1; end
	if (g >= 4000) begin errors = errors + 1; $display("FAIL: IWM never ready"); end
	swim_wr(4'd13, b);
end
endtask

// write sector n under the selected drive's head
task guest_write(input integer t, input side, input integer n, input lands);
	integer q, g;
begin
	seek(t, side);
	for (q = 0; q < 512; q = q + 1) pay[q] = $random(seed);
	build_field(n);
	swim_wr(4'd15, 8'h00);
	for (q = 0; q < encn; q = q + 1) iwm_put(encb[q]);
	g = 0; hs = 0;
	while (!hs[7] && g < 4000) begin swim_rd(4'd12, hs); g = g + 1; end
	repeat (700) @(posedge clk);
	swim_wr(4'd14, 8'h00);
	if (lands) for (q = 0; q < 512; q = q + 1) gold[drv][blk_of(t, side, n)*512 + q] = pay[q];
end
endtask

// ------------------------------------------------- 1.44 MB, ISM mode
task ism_strobe(input [2:0] ca);
begin
	swim_wr(4'h4, {5'b11110, ca}); swim_wr(4'h4, {5'b11111, ca}); swim_wr(4'h4, {5'b11110, ca});
end
endtask

task ism_drive(input integer d);
begin
	swim_wr(4'h6, 8'h06);
	swim_wr(4'h7, d ? 8'h84 : 8'h82);
	drv = d;
end
endtask

task ism_seek(input integer t);
begin
	SEL = 0;
	repeat (20) @(posedge clk);
	ism_strobe({t < cur_track[drv], 2'b00});
	repeat (t > cur_track[drv] ? t - cur_track[drv] : cur_track[drv] - t) begin
		ism_strobe(3'b001); repeat (4000) @(posedge clk);
	end
	cur_track[drv] = t;
end
endtask

task ism_pop(output [7:0] b);
	integer g;
begin
	hs = 0; g = 0;
	while (!hs[7] && g < 20000) begin swim_rd(4'h7, hs); g = g + 1; end
	if (!hs[7]) begin errors = errors + 1; $display("FAIL: drive %0d delivers nothing", drv + 1); end
	swim_rd(4'h1, b);
end
endtask

task ism_push(input [3:0] a, input [7:0] b);
	integer g;
begin
	hs = 0; g = 0;
	while (!hs[7] && g < 20000) begin swim_rd(4'h7, hs); g = g + 1; end
	if (!hs[7]) begin errors = errors + 1; $display("FAIL: drive %0d takes nothing", drv + 1); end
	swim_wr(a, b);
end
endtask

// arm a read and stop just past the ID field of sector n (1-based)
task ism_find(input integer t, input side, input integer n);
	reg [63:0] last;
	reg  [7:0] b;
	integer    g;
begin
	ism_seek(t);
	SEL = side;
	repeat (20) @(posedge clk);
	swim_wr(4'h4, 8'hF4);
	swim_rd(4'h2, b);
	swim_wr(4'h6, 8'h18); swim_wr(4'h7, 8'h01); swim_wr(4'h6, 8'h01);
	swim_rd(4'h2, b);
	swim_wr(4'h7, 8'h08);
	last = 0; g = 0;
	while (last !== {32'hA1A1A1FE, 1'b0, t[6:0], 7'd0, side, n[7:0], 8'h02} && g < 14000) begin
		ism_pop(b); last = {last[55:0], b}; g = g + 1;
	end
	if (g >= 14000) begin errors = errors + 1; $display("FAIL: drive %0d track %0d side %0d sector %0d not found", drv + 1, t, side, n); end
	ism_pop(b); ism_pop(b);
end
endtask

function integer mfm_ofs(input integer t, input side, input integer n);
	mfm_ofs = ((t*2 + side)*18 + n - 1) * 512;
endfunction

task mfm_write(input integer t, input side, input integer n, input accept);
	integer q;
	reg [7:0] b;
begin
	for (q = 0; q < 512; q = q + 1) pay[q] = $random(seed);
	ism_find(t, side, n);
	swim_wr(4'h6, 8'h18); swim_wr(4'h7, 8'h01); swim_wr(4'h6, 8'h01);
	swim_wr(4'h7, 8'h10);
	swim_wr(4'h0, 8'h00); swim_wr(4'h0, 8'h00);
	swim_wr(4'h7, 8'h08);
	repeat (10) ism_push(4'h0, 8'h00);
	repeat (3) ism_push(4'h1, 8'hA1);
	ism_push(4'h0, 8'hFB);
	for (q = 0; q < 512; q = q + 1) ism_push(4'h0, pay[q]);
	ism_push(4'h2, 8'h00);
	repeat (3) ism_push(4'h0, 8'h4E);
	swim_rd(4'h2, b);
	if (b) begin errors = errors + 1; $display("FAIL: ISM error %h during the write", b); end
	swim_wr(4'h6, 8'h18);
	if (accept) for (q = 0; q < 512; q = q + 1) gold[drv][mfm_ofs(t, side, n) + q] = pay[q];
end
endtask

task mfm_read(input integer t, input side, input integer n);
	integer q, bad;
	reg [31:0] last;
	reg  [7:0] b;
begin
	ism_find(t, side, n);
	last = 0; q = 0; bad = 0;
	while (last !== 32'hA1A1A1FB && q < 100) begin ism_pop(b); last = {last[23:0], b}; q = q + 1; end
	for (q = 0; q < 512; q = q + 1) begin
		ism_pop(b);
		if (b !== gold[drv][mfm_ofs(t, side, n) + q]) bad = bad + 1;
	end
	swim_wr(4'h6, 8'h18);
	if (bad) begin errors = errors + 1; $display("FAIL: drive %0d track %0d side %0d sector %0d: %0d bytes wrong", drv + 1, t, side, n, bad); end
	else $display("ok   drive %0d track %0d side %0d sector %0d read back", drv + 1, t, side, n);
end
endtask

task mfm_main;
	integer d;
begin
	mount(0, 0); mount(1, 0);
	check_all("mounts");
	expect_ins(2'b11, "mounts");
	swim_wr(4'hF, 8'h57); swim_wr(4'hF, 8'h17); swim_wr(4'hF, 8'h57); swim_wr(4'hF, 8'h57);
	swim_wr(4'h5, 8'h20); swim_wr(4'h6, 8'h04);
	for (d = 0; d < 2; d = d + 1) begin
		ism_drive(d);
		SEL = 1; repeat (20) @(posedge clk); ism_strobe(3'b001); SEL = 0;
	end
	ism_drive(1); mfm_write(2, 1, 7, 1);
	ism_drive(0); mfm_write(1, 0, 12, 1);
	check_all("a write on each drive");
	ism_drive(1); mfm_read(2, 1, 7); mfm_read(2, 1, 12);
	ism_drive(0); mfm_read(1, 0, 12);

	option(0);
	ism_drive(1); mfm_write(2, 1, 9, 0);
	ism_drive(0); mfm_write(1, 0, 3, 0);
	check_all("option Off");
	option(1);
	ism_drive(1); mfm_write(2, 1, 9, 1);
	check_all("option On again");
	mount(1, 1);
	wait_idle;
	ism_drive(1); mfm_write(2, 1, 11, 0);
	check_all("read-only disk 2");
end
endtask

task mount(input integer d, input ro);
begin
	@(negedge clk); img_size = FBYTES; img_readonly = ro; img_mounted[d] = 1;
	@(negedge clk); img_mounted[d] = 0;
end
endtask

task wait_idle;
	integer g, quiet;
begin
	g = 0; quiet = 0;
	while (quiet < 3000 && g < 300000000) begin
		@(posedge clk); g = g + 1;
		if (hps_busy || |{ldr_req, wc_req, rd_req, sd_rd, sd_wr, drive[0].slot.loading, drive[1].slot.loading}) quiet = 0;
		else quiet = quiet + 1;
	end
	if (quiet < 3000) begin errors = errors + 1; $display("FAIL: never idle"); end
end
endtask

task check_all(input [255:0] tag);
	integer d, w, bs, bf;
begin
	wait_idle;
	for (d = 0; d < 2; d = d + 1) begin
		bs = 0; bf = 0;
		for (w = 0; w < FWORDS; w = w + 1) begin
			if (mem[base_of(d) + w] !== {gold[d][2*w], gold[d][2*w+1]}) bs = bs + 1;
			if (fm[d][w]            !== {gold[d][2*w+1], gold[d][2*w]}) bf = bf + 1;
		end
		if (bs || bf) begin errors = errors + 1; $display("FAIL [%0s] disk %0d: %0d SDRAM and %0d file words wrong", tag, d + 1, bs, bf); end
		else $display("ok   [%0s] disk %0d", tag, d + 1);
	end
end
endtask

task expect_ins(input [1:0] want, input [255:0] tag);
	if (dsk_ins !== want) begin errors = errors + 1; $display("FAIL [%0s]: inserted %b, expected %b", tag, dsk_ins, want); end
	else $display("ok   [%0s] inserted %b", tag, dsk_ins);
endtask

// WR_QUIET is shortened below, so this outlasts it
task option(input on);
begin
	write_enable = on;
	repeat (3000) @(posedge clk);
end
endtask

task expect_wp(input [1:0] want, input [255:0] tag);
	reg [1:0] got;
begin
	got = {dut.ext.floppyExt.writeLocked, dut.floppyInt.writeLocked};
	if (got !== want) begin errors = errors + 1; $display("FAIL [%0s]: locked %b, expected %b", tag, got, want); end
	else $display("ok   [%0s] locked %b", tag, got);
end
endtask

// ------------------------------------------------------------- MOOF disks
integer bbase, bpos, blen;             // the track being built
integer tr_block[0:1][0:5], tr_bits[0:1][0:5];

task moof_header(input integer d, input [7:0] kind, input [7:0] ticks, input lock);
	integer k;
	reg [63:0] sig;
	reg [95:0] ids;
begin
	for (k = 0; k < FBYTES; k = k + 1) gold[d][k] = 8'h00;
	sig = 64'h4D4F4F46FF0A0D0A;
	for (k = 0; k < 8; k = k + 1) gold[d][k] = sig[63-8*k -: 8];
	for (k = 8; k < 12; k = k + 1) gold[d][k] = 8'h5A;         // CRC32
	ids = "INFOTMAPTRKS";
	for (k = 0; k < 4; k = k + 1) begin
		gold[d][12 + k]  = ids[95-8*k -: 8];
		gold[d][80 + k]  = ids[63-8*k -: 8];
		gold[d][248 + k] = ids[31-8*k -: 8];
	end
	gold[d][16] = 60; gold[d][84] = 160; gold[d][20] = 1;
	gold[d][21] = kind; gold[d][22] = lock; gold[d][24] = ticks;
	for (k = 0; k < 160; k = k + 1) gold[d][88 + k] = 8'hFF;
end
endtask

task moof_track(input integer d, input integer k, input integer blk, input integer bits);
begin
	tr_block[d][k] = blk; tr_bits[d][k] = bits;
	gold[d][88 + k] = k;
	gold[d][256 + 8*k] = blk & 255; gold[d][257 + 8*k] = blk >> 8;
	gold[d][258 + 8*k] = (bits + 4095) / 4096;
	gold[d][260 + 8*k] = bits & 255; gold[d][261 + 8*k] = (bits >> 8) & 255;
	gold[d][262 + 8*k] = bits >> 16;
	bbase = blk * 512; bpos = 0; blen = bits;
end
endtask

task put_bit(input integer d, input b);
begin
	gold[d][bbase + (bpos >> 3)][7 - (bpos & 7)] = b;
	bpos = (bpos + 1 == blen) ? 0 : bpos + 1;
end
endtask

task put_byte(input integer d, input [7:0] b);
	integer k;
	for (k = 7; k >= 0; k = k - 1) put_bit(d, b[k]);
endtask

reg mprev;
task put_mfm(input integer d, input [7:0] b);
	integer k;
	for (k = 7; k >= 0; k = k - 1) begin put_bit(d, !(mprev || b[k])); put_bit(d, b[k]); mprev = b[k]; end
endtask
task put_a1(input integer d);
	integer k;
	reg [15:0] w;
begin w = 16'h4489; for (k = 15; k >= 0; k = k - 1) put_bit(d, w[k]); mprev = 1; end
endtask
function [15:0] crc_step(input [15:0] c, input [7:0] b);
	integer k;
begin
	crc_step = c;
	for (k = 7; k >= 0; k = k - 1)
		crc_step = (crc_step << 1) ^ ((crc_step[15] ^ b[k]) ? 16'h1021 : 16'h0000);
end
endfunction

// address fields only, on 10-bit sync: a protected disk need not hold a file
task gcr_track(input integer d, input integer t, input side, input integer blk, input integer bits);
	integer n, q;
	reg [7:0] f [0:9];
begin
	moof_track(d, t*2 + side, blk, bits);
	for (q = 0; q < bits; q = q + 1) put_bit(d, (q % 10) < 8);
	for (n = 0; n < 4; n = n + 1) begin
		bpos = (n == 3) ? bits - 2000 : 1000 + n * 9000;   // 3 wraps
		for (q = 0; q < 6; q = q + 1) begin put_byte(d, 8'hFF); put_bit(d, 0); put_bit(d, 0); end
		f[0] = 8'hD5; f[1] = 8'hAA; f[2] = 8'h96; f[3] = gt[t]; f[4] = gt[n];
		f[5] = gt[side ? 32 : 0]; f[6] = gt[34]; f[7] = gt[t ^ n ^ (side ? 32 : 0) ^ 34];
		f[8] = 8'hDE; f[9] = 8'hAA;
		for (q = 0; q < 10; q = q + 1) put_byte(d, f[q]);
	end
end
endtask

task hd_track(input integer d, input integer t, input side, input integer blk, input integer bits);
	integer n, q;
	reg [15:0] c;
	reg  [7:0] b;
begin
	moof_track(d, t*2 + side, blk, bits);
	mprev = 0;
	repeat (80) put_mfm(d, 8'h4E);
	for (n = 1; n <= 18; n = n + 1) begin
		repeat (12) put_mfm(d, 8'h00);
		repeat (3) put_a1(d);
		c = 16'hCDB4;
		for (q = 0; q < 5; q = q + 1) begin
			b = q == 0 ? 8'hFE : q == 1 ? t : q == 2 ? side : q == 3 ? n : 8'h02;
			put_mfm(d, b); c = crc_step(c, b);
		end
		put_mfm(d, c[15:8]); put_mfm(d, c[7:0]);
		repeat (22) put_mfm(d, 8'h4E);
		repeat (12) put_mfm(d, 8'h00);
		repeat (3) put_a1(d);
		c = crc_step(16'hCDB4, 8'hFB); put_mfm(d, 8'hFB);
		for (q = 0; q < 512; q = q + 1) begin b = q * 7 + n; put_mfm(d, b); c = crc_step(c, b); end
		put_mfm(d, c[15:8]); put_mfm(d, c[7:0]);
		repeat (84) put_mfm(d, 8'h4E);
	end
	while (bpos != 0) begin put_bit(d, 0); if (bpos != 0) put_bit(d, 1); end
end
endtask

task gold_to_file(input integer d);
	integer k;
	for (k = 0; k < FWORDS; k = k + 1) fm[d][k] = {gold[d][2*k+1], gold[d][2*k]};
endtask

// the cells a write should leave, in the order they pass the head
reg     want [0:20000];
reg     care [0:20000];
integer wantn;

// Wait for the card, then: SDRAM and file agree; if a write was due, its cells
// are in track k once and unbroken; nothing else moved but the CRC. The file
// then becomes the reference. `slack` cells each side may differ.
task moof_check(input integer d, input integer k, input landed, input integer slack, input [255:0] tag);
	integer w, p, q, at, hits, bad, base, bits, away;
	reg     m;
begin
	wait_idle;
	bad = 0;
	for (w = 0; w < FWORDS; w = w + 1)
		if (mem[base_of(d) + w] !== {fm[d][w][7:0], fm[d][w][15:8]}) bad = bad + 1;
	if (bad) begin errors = errors + 1; $display("FAIL [%0s] disk %0d: %0d words differ between SDRAM and the file", tag, d + 1, bad); end
	base = tr_block[d][k] * 512; bits = tr_bits[d][k]; hits = 0; at = 0;
	if (landed) begin
		for (p = 0; p < bits; p = p + 1) begin
			m = 1;
			for (q = 0; m && q < wantn; q = q + 1)
				if (care[q] && file_bit(d, base, (p + q) % bits) !== want[q]) m = 0;
			if (m) begin hits = hits + 1; at = p; end
		end
		if (hits != 1) begin errors = errors + 1; $display("FAIL [%0s] disk %0d: the written cells are in the track %0d times", tag, d + 1, hits); end
		for (w = 8; w < 12; w = w + 1) gold[d][w] = 0;
	end
	bad = 0;
	for (w = 0; w < FBYTES; w = w + 1)
		if (!landed || w < base || w >= base + (bits + 7) / 8)
			if ((w[0] ? fm[d][w >> 1][15:8] : fm[d][w >> 1][7:0]) !== gold[d][w]) bad = bad + 1;
	if (landed) for (p = 0; p < bits; p = p + 1) begin
		away = (p - at + slack + bits) % bits;
		if (away >= wantn + 2 * slack && file_bit(d, base, p) !== gold[d][base + (p >> 3)][7 - (p & 7)]) bad = bad + 1;
	end
	if (bad) begin errors = errors + 1; $display("FAIL [%0s] disk %0d: %0d changes outside the write", tag, d + 1, bad); end
	else if (!landed || hits == 1) $display("ok   [%0s] disk %0d%s", tag, d + 1, (landed && at + wantn > bits) ? ", across the end of the track" : "");
	for (w = 0; w < FBYTES; w = w + 1) gold[d][w] = w[0] ? fm[d][w >> 1][15:8] : fm[d][w >> 1][7:0];
end
endtask
function file_bit(input integer d, input integer base, input integer p);
	integer a;
begin
	a = base + (p >> 3);
	file_bit = fm[d][a >> 1][(a[0] ? 8 : 0) + 7 - (p & 7)];
end
endfunction

task iwm_get(output [7:0] b);
	integer g;
begin
	g = 0; b = 0;
	while (!b[7] && g < 400) begin swim_rd(4'd12, b); g = g + 1; end
	if (!b[7]) begin $display("FAIL: drive %0d has no bytes\nRESULT: FAIL", drv + 1); $finish; end
end
endtask

task gcr_find(input integer t, input side, input integer n);
	reg [39:0] last;
	reg  [7:0] b;
	integer    g;
begin
	seek(t, 0);
	drive_wr(1'b1, 1'b0, 1'b0);            // motor on
	park_head(side);
	last = 0; g = 0;
	while (last !== {24'hD5AA96, gt[t], gt[n]} && g < 25000) begin iwm_get(b); last = {last[31:0], b}; g = g + 1; end
	if (g >= 25000) begin errors = errors + 1; $display("FAIL: track %0d side %0d sector %0d not found", t, side, n); end
	repeat (5) iwm_get(b);                 // to the end of the field
end
endtask

// `early`: the write is entered with its first byte, as the ROM does it
task moof_put(input integer n, input early);
	integer q, g;
begin
	for (q = 0; q < 512; q = q + 1) pay[q] = $random(seed);
	build_field(n);
	// The driver's sync: ones and zeros staggered so that any reader falls
	// into step. build_field's plain FFs only suit a byte-wide drive.
	for (q = encn - 1; q >= 0; q = q - 1) encb[q + 16] = encb[q];
	for (q = 0; q < 16; q = q + 1) case (q % 5)
		0: encb[q] = 8'hFF; 1: encb[q] = 8'h3F; 2: encb[q] = 8'hCF; 3: encb[q] = 8'hF3; 4: encb[q] = 8'hFC;
	endcase
	encn = encn + 16;
	if (early) begin swim_rd(4'd13, hs); swim_wr(4'd15, encb[0]); end
	else       begin swim_wr(4'd15, 8'h00); iwm_put(encb[0]); end
	for (q = 1; q < encn; q = q + 1) iwm_put(encb[q]);
	g = 0;
	hs = 8'h40;
	while (hs[6] && g < 4000) begin swim_rd(4'd12, hs); g = g + 1; end
	if (g >= 4000) begin errors = errors + 1; $display("FAIL: the end of the write is not reported"); end
	swim_wr(4'd14, 8'h00);
	wantn = 8 * encn;
	for (q = 0; q < wantn; q = q + 1) begin want[q] = encb[q >> 3][7 - (q & 7)]; care[q] = 1; end
end
endtask

task moof_read(input integer t, input side, input integer n);
	integer q, bad;
	reg [23:0] last;
	reg  [7:0] b;
begin
	gcr_find(t, side, n);
	last = 0; q = 0; bad = 0;
	while (last !== 24'hD5AAAD && q < 400) begin iwm_get(b); last = {last[15:0], b}; q = q + 1; end
	for (q = 23; q < encn - 1; q = q + 1) begin iwm_get(b); if (b !== encb[q]) bad = bad + 1; end
	if (bad) begin errors = errors + 1; $display("FAIL: drive %0d track %0d side %0d sector %0d: %0d bytes wrong", drv + 1, t, side, n, bad); end
	else $display("ok   drive %0d track %0d side %0d sector %0d read back", drv + 1, t, side, n);
end
endtask

task moof_main;
	integer d;
begin
	FBYTES = 262144 + 300; FWORDS = FBYTES / 2;      // ends inside a block
	for (d = 0; d < 2; d = d + 1) begin
		moof_header(d, 8'd2, 8'd16, 1'b0);
		gcr_track(d, 0, 0, 3, 74640);
		gcr_track(d, 0, 1, 60, 74643);               // ends inside a byte
		gcr_track(d, 1, 0, 120, 75001);
		gcr_track(d, 1, 1, 493, 74705);              // to the end of the file
		gold_to_file(d);
	end
	mount(0, 0); mount(1, 0);
	wait_idle;
	expect_ins(2'b11, "MOOF mounts"); expect_wp(2'b00, "MOOF mounts");
	swim_wr(4'd9, 8'h00); swim_wr(4'd14, 8'h00); swim_wr(4'd12, 8'h00);

	sel_drive(0);
	gcr_find(0, 0, 1); moof_put(1, 0); moof_check(0, 0, 1, 0, "drive 1"); moof_read(0, 0, 1);
	gcr_find(0, 1, 3); moof_put(3, 1); moof_check(0, 1, 1, 0, "wrap"); moof_read(0, 1, 3);
	sel_drive(1);
	gcr_find(1, 1, 3); moof_put(3, 1); moof_check(1, 3, 1, 0, "drive 2, last block"); moof_read(1, 1, 3);
	gcr_find(1, 0, 0); moof_put(0, 1); moof_check(1, 2, 1, 0, "drive 2"); moof_read(1, 0, 0);
	moof_check(0, 0, 0, 0, "drive 1 untouched");

	// the same sector again, then a step straight after the write
	gcr_find(1, 0, 0); moof_put(0, 1); seek(0, 0);
	moof_check(1, 2, 1, 0, "step after a write");

	seek(2, 0); moof_put(1, 1);                      // no bitstream
	moof_check(1, 0, 0, 0, "blank track");

	option(0); expect_wp(2'b11, "MOOF Off");
	gcr_find(0, 0, 2); guest_locked; moof_check(1, 0, 0, 0, "MOOF Off");
	option(1);
	gcr_find(0, 0, 2); moof_put(2, 1); moof_check(1, 0, 1, 0, "MOOF On again"); moof_read(0, 0, 2);

	gold[1][22] = 1; gold_to_file(1); mount(1, 0); wait_idle;
	expect_wp(2'b10, "captured locked");
	gcr_find(0, 0, 1); guest_locked; moof_check(1, 0, 0, 0, "captured locked");
end
endtask

// a write the drive refuses must still take every byte
task guest_locked;
	integer q;
begin
	swim_wr(4'd15, 8'h00);
	for (q = 0; q < 300; q = q + 1) iwm_put(8'hD5);
	swim_wr(4'd14, 8'h00);
end
endtask

// mfm_write's cells, from its first sync byte to its last gap byte
task want_mfm;
	integer q;
	reg [15:0] c;
begin
	wantn = 0; mprev = 0;
	for (q = 0; q < 12; q = q + 1) want_byte(8'h00);
	care[0] = 0;                                     // follows the old data
	repeat (3) want_word(16'h4489);
	mprev = 1;
	c = crc_step(16'hCDB4, 8'hFB); want_byte(8'hFB);
	for (q = 0; q < 512; q = q + 1) begin want_byte(pay[q]); c = crc_step(c, pay[q]); end
	want_byte(c[15:8]); want_byte(c[7:0]); want_byte(8'h4E);
end
endtask
task want_word(input [15:0] w);
	integer k;
	for (k = 15; k >= 0; k = k - 1) begin want[wantn] = w[k]; care[wantn] = 1; wantn = wantn + 1; end
endtask
task want_byte(input [7:0] b);
	integer k;
	for (k = 7; k >= 0; k = k - 1) begin
		want[wantn] = !(mprev || b[k]); want[wantn+1] = b[k];
		care[wantn] = 1; care[wantn+1] = 1; wantn = wantn + 2; mprev = b[k];
	end
endtask

task hd_read(input integer t, input side, input integer n);
	integer q, bad;
	reg [31:0] last;
	reg  [7:0] b;
begin
	ism_find(t, side, n);
	last = 0; q = 0; bad = 0;
	while (last !== 32'hA1A1A1FB && q < 100) begin ism_pop(b); last = {last[23:0], b}; q = q + 1; end
	for (q = 0; q < 512; q = q + 1) begin ism_pop(b); if (b !== pay[q]) bad = bad + 1; end
	ism_pop(b);
	hs = 0; while (!hs[7]) swim_rd(4'h7, hs);
	if (hs[1]) bad = bad + 1;                        // CRC, as the ROM tests it
	swim_wr(4'h6, 8'h18);
	if (bad) begin errors = errors + 1; $display("FAIL: drive %0d track %0d side %0d sector %0d: %0d wrong", drv + 1, t, side, n, bad); end
	else $display("ok   drive %0d track %0d side %0d sector %0d read back", drv + 1, t, side, n);
end
endtask

task hd_main;
	integer d;
begin
	FBYTES = 4194304; FWORDS = 2097152;
	for (d = 0; d < 2; d = d + 1) begin
		moof_header(d, 8'd3, 8'd8, 1'b0);
		hd_track(d, 0, 0, 3, 200000);
		hd_track(d, 1, 0, 100, 200011);
		hd_track(d, 1, 1, 8143, 200000);             // ends with the file
		gold_to_file(d);
	end
	mount(0, 0); mount(1, 0);
	wait_idle;
	expect_ins(2'b11, "HD MOOF mounts"); expect_wp(2'b00, "HD MOOF mounts");
	swim_wr(4'hF, 8'h57); swim_wr(4'hF, 8'h17); swim_wr(4'hF, 8'h57); swim_wr(4'hF, 8'h57);
	swim_wr(4'h5, 8'h20); swim_wr(4'h6, 8'h04);
	for (d = 0; d < 2; d = d + 1) begin
		ism_drive(d);
		SEL = 1; repeat (20) @(posedge clk); ism_strobe(3'b001); SEL = 0;
	end
	ism_drive(1); mfm_write(1, 1, 18, 0); want_mfm; moof_check(1, 3, 1, 48, "HD drive 2, end of the file"); hd_read(1, 1, 18);
	ism_drive(0); mfm_write(1, 0, 5, 0);  want_mfm; moof_check(0, 2, 1, 48, "HD drive 1"); hd_read(1, 0, 5);
	moof_check(1, 0, 0, 0, "HD drive 2 untouched");
	option(0);
	mfm_write(0, 0, 9, 0); moof_check(0, 0, 0, 0, "HD Off");
	option(1);
	mfm_write(0, 0, 9, 0); want_mfm; moof_check(0, 0, 1, 48, "HD On again"); hd_read(0, 0, 9);
end
endtask

task gcr_main;
	integer k;
begin
	mount(0, 0);
	repeat (300000) @(posedge clk);
	mount(1, 0);
	check_all("T1 overlapping mounts");
	expect_ins(2'b11, "T1");

	swim_wr(4'd9, 8'h00); swim_wr(4'd14, 8'h00); swim_wr(4'd12, 8'h00);
	sel_drive(0); guest_write(0, 0, 3, 1); guest_write(17, 1, 5, 1);
	check_all("T2 write drive 1");
	sel_drive(1); guest_write(0, 0, 4, 1); guest_write(40, 1, 7, 1); guest_write(79, 0, 7, 1);
	check_all("T2 write drive 2");

	for (k = 0; k < 6; k = k + 1) begin
		sel_drive(k & 1);
		guest_write(20 + k, k[1], k, 1);
	end
	check_all("T3 alternating");

	mount(1, 0);
	sel_drive(0); guest_write(30, 0, 2, 1); guest_write(31, 1, 3, 1);
	if (!drive[1].slot.loading) $display("note: disk 2 finished loading before the T4 writes");
	check_all("T4 write during reload");
	expect_ins(2'b11, "T4");

	mount(1, 1);
	wait_idle;
	sel_drive(1); guest_write(41, 0, 1, 0);
	sel_drive(0); guest_write(32, 0, 1, 1);
	check_all("T5 read-only disk 2");

	SEL = 0; sel_drive(1); drive_wr(1'b1, 1'b1, 1'b1);
	expect_ins(2'b01, "T6 eject disk 2");
	dut.ext.floppyExt.ejectIndicatorTimer = 24'd1;   // skip the 2 s hold
	repeat (20) @(posedge clk);
	mount(1, 0); wait_idle;
	expect_ins(2'b11, "T6 disk 2 back");
	SEL = 0; sel_drive(0); drive_wr(1'b1, 1'b1, 1'b1);
	expect_ins(2'b10, "T6 eject disk 1");
	dut.floppyInt.ejectIndicatorTimer = 24'd1;
	repeat (20) @(posedge clk);
	mount(0, 0); wait_idle;
	expect_ins(2'b11, "T7 disk 1 back");

	option(0); expect_wp(2'b11, "T7 Off");
	sel_drive(0); guest_write(33, 0, 1, 0);
	sel_drive(1); guest_write(42, 1, 2, 0);
	check_all("T7 Off");
	option(1); expect_wp(2'b00, "T7 On");
	sel_drive(0); guest_write(33, 0, 1, 1);
	sel_drive(1); guest_write(42, 1, 2, 1);
	check_all("T7 On");
	fork
		guest_write(43, 0, 3, 1);
		begin : off_mid_sector
			integer g;
			g = 0;
			while (!dut.ext.floppyExt.wrpath.writeBusyReg && g < 40000000) begin @(posedge clk); g = g + 1; end
			repeat (60000) @(posedge clk);
			if (!dut.ext.floppyExt.wrpath.wrBusy) begin errors = errors + 1; $display("FAIL [T7]: not writing when the option changed"); end
			write_enable = 0;
			repeat (20) @(posedge clk);
			expect_wp(2'b01, "T7 Off mid-sector");
		end
	join
	repeat (3000) @(posedge clk);
	check_all("T7 Off mid-sector");
	expect_wp(2'b11, "T7 after the sector");
end
endtask

initial begin : main
	integer d, b;
	if ($test$plusargs("mfm")) begin FBYTES = 1474560; FWORDS = 737280; end
	gt[0]=8'h96; gt[1]=8'h97; gt[2]=8'h9a; gt[3]=8'h9b; gt[4]=8'h9d; gt[5]=8'h9e;
	gt[6]=8'h9f; gt[7]=8'ha6; gt[8]=8'ha7; gt[9]=8'hab; gt[10]=8'hac; gt[11]=8'had;
	gt[12]=8'hae; gt[13]=8'haf; gt[14]=8'hb2; gt[15]=8'hb3; gt[16]=8'hb4; gt[17]=8'hb5;
	gt[18]=8'hb6; gt[19]=8'hb7; gt[20]=8'hb9; gt[21]=8'hba; gt[22]=8'hbb; gt[23]=8'hbc;
	gt[24]=8'hbd; gt[25]=8'hbe; gt[26]=8'hbf; gt[27]=8'hcb; gt[28]=8'hcd; gt[29]=8'hce;
	gt[30]=8'hcf; gt[31]=8'hd3; gt[32]=8'hd6; gt[33]=8'hd7; gt[34]=8'hd9; gt[35]=8'hda;
	gt[36]=8'hdb; gt[37]=8'hdc; gt[38]=8'hdd; gt[39]=8'hde; gt[40]=8'hdf; gt[41]=8'he5;
	gt[42]=8'he6; gt[43]=8'he7; gt[44]=8'he9; gt[45]=8'hea; gt[46]=8'heb; gt[47]=8'hec;
	gt[48]=8'hed; gt[49]=8'hee; gt[50]=8'hef; gt[51]=8'hf2; gt[52]=8'hf3; gt[53]=8'hf4;
	gt[54]=8'hf5; gt[55]=8'hf6; gt[56]=8'hf7; gt[57]=8'hf9; gt[58]=8'hfa; gt[59]=8'hfb;
	gt[60]=8'hfc; gt[61]=8'hfd; gt[62]=8'hfe; gt[63]=8'hff;


	// block number in bytes 0/1, then a ramp that differs per disk; block 2
	// has an HFS MDB so the loader finds a double-sided volume
	for (d = 0; d < 2; d = d + 1) begin
		cur_track[d] = 0; fetches[d] = 0; file_wr[d] = 0;
		for (i = 0; i < FBYTES; i = i + 1) begin
			b = i >> 9;
			gold[d][i] = ((i & 511) == 0) ? (b & 255) : ((i & 511) == 1) ? ((b >> 8) & 255)
			           : ((b * (3 + 4*d) + (i & 511) + 91*d) & 255);
		end
		gold[d][1024] = 8'h42; gold[d][1025] = 8'h44;
		gold[d][1042] = 8'h06; gold[d][1043] = 8'h3A;
		gold[d][1044] = 0; gold[d][1045] = 0; gold[d][1046] = 8'h02; gold[d][1047] = 0;
		for (i = 0; i < FWORDS; i = i + 1) fm[d][i] = {gold[d][2*i+1], gold[d][2*i]};
	end
	for (i = 0; i < 65536; i = i + 1) begin ram_gold[i] = i ^ 16'hC3A5; mem[i] = i ^ 16'hC3A5; end

	repeat (40) @(posedge clk);
	pll_locked = 1; _reset = 1;
	while (!memory_ready) @(posedge clk);
	repeat (40) @(posedge clk);
	cpu_run = 1;

	if ($test$plusargs("moofhd")) hd_main;
	else if ($test$plusargs("moof")) moof_main;
	else if ($test$plusargs("mfm")) mfm_main;
	else gcr_main;

	cpu_run = 0;
	repeat (200) @(posedge clk);
	b = 0;
	for (i = 0; i < 65536; i = i + 1) if (mem[i] !== ram_gold[i]) b = b + 1;
	if (b) begin errors = errors + 1; $display("FAIL: %0d words of CPU RAM changed", b); end
	$display("fetches %0d/%0d (%0d bad), CPU reads %0d (%0d bad), file blocks written %0d/%0d",
	         fetches[0], fetches[1], fetch_errs, cpu_reads, cpu_errs, file_wr[0], file_wr[1]);
	if (late) begin errors = errors + 1; $display("FAIL: %0d of %0d windows opened late", late, windows); end
	if (fetches[0] < 1000 || fetches[1] < 1000 || cpu_reads < 1000) begin errors = errors + 1; $display("FAIL: checks did not run"); end
	errors = errors + fetch_errs + cpu_errs;
	if (errors == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL (%0d)", errors);
	$finish;
end

endmodule
