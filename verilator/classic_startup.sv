// From verilator/: make classic-startup
// obj_dir_classic/Vclassic_startup +rom="path to 3193670E ROM"
// Add +fast-ram for the diagnostic RAM probe. +cycles=N sets the clock budget.
// +require-march checks stock POST through the first motherboard test write.
// +readback checks the fill and first XOR. +fast-ram +short-march runs POST with 4 KB.
// +trace-boot measures the ROM delay and traces SCSI/IWM register accesses.
// +trace-egret=N traces the ADB wait and VIA/Egret exchange from clock N.
// +disk=path mounts a raw disk at SCSI ID 0 and aborts on writes.
// +ram-writes keeps guest writes in memory until the simulator exits.
// +boot-lba=N requires a two-sector READ(10) and traces the boot entry branch.
// +require-entry also requires the System 7.1 boot branch and its destination.
// +trace-init logs retired instructions and disk reads after boot-block entry.
// +short-delay reduces the SCSI reset delay in the +fast-ram +short-march diagnostic.
// +short-adb-scan limits ADB address collision checks to one pass in that diagnostic.
// +short-select bounds the SCSI target response poll in that diagnostic.
module classic_startup;
	bit clk, cpu, reset = 1;
	bit disk_mounted, disk_ack, disk_buff_wr;
	bit [7:0] disk_buff_addr;
	bit [15:0] disk_buff_data;
	bit [63:0] disk_size;
	wire [31:0] sd_lba[3];
	wire [2:0] sd_rd, sd_wr;
	wire [15:0] sd_buff_din[3];
	bit ram_writes;
	bit [15:0] shadow[int unsigned];
	emu #(.EAGLE(1)) dut (
		.clk_sys(clk), .clk_cpu(cpu), .reset(reset), .serial_rxd(1'b1),
		.img_mounted({2'b0, disk_mounted}), .img_size(disk_size),
		.sd_lba(sd_lba), .sd_rd(sd_rd), .sd_wr(sd_wr), .sd_ack({2'b0, disk_ack}),
		.sd_buff_addr(disk_buff_addr), .sd_buff_dout(disk_buff_data), .sd_buff_wr(disk_buff_wr),
		.sd_buff_din(sd_buff_din)
	);
	wire [31:0] pc = dut.cpu030.cpu.dbg_pc;
	wire [31:0] addr = dut.tg68_a;
	int cycles, limit, transfers, screens, probes, pvia, ram_accesses;
	bit overlay = 1, configured, march, fast_ram, require_march, saw_e4, saw_c4;
	bit prev_as = 1;
	bit readback, short_march, post_ram, acked;
	int filled, reads, rewrites;
	bit in_handler, via_test, dispatched;
	int interrupts, scsi, floppy;
	bit trace_boot, short_delay, short_adb_scan, short_select, in_boot_delay;
	bit boot_search, selecting, prev_selecting;
	int delay_start, delay_exits, scsi_trace_before, scsi_trace_after, floppy_trace;
	int egret_trace_start, via_services, via_events, handshake_events;
	bit trace_egret, adb_wait, adb_done, flag_seen;
	bit [31:0] flag_addr, egret_prev_pc;
	bit [7:0] flag_byte;
	bit [2:0] prev_handshake;
	wire [2:0] handshake = {dut.dc0.egret_dbg_tip, dut.dc0.egret_dbg_byteack, dut.dc0.egret_dbg_treq};
	wire [3:0] via_reg = dut.dc0.cpuAddrRegHi;
	wire [15:0] bus_data = dut._cpuRW ? dut.cpu030.din : dut.cpuDataOut;
	wire [7:0] flag_data = flag_addr[0] ? bus_data[7:0] : bus_data[15:8];
	wire flag_selected = flag_addr[0] ? !dut._cpuLDS : !dut._cpuUDS;
	function automatic [31:0] lowmem(input int a);
		return {dut.ram.mem[a/2], dut.ram.mem[a/2+1]};
	endfunction
	string rom, disk;
	int fd, disk_fd, disk_reads;
	int unsigned boot_lba;
	bit check_boot, require_entry, boot_data, boot_complete, boot_branch, boot_executed;
	bit [31:0] entry_pc;
	int entry_trace;
	bit trace_init;
	bit [15:0] blocks[512];

	initial begin
		check_boot = $value$plusargs("boot-lba=%d", boot_lba);
		require_entry = $test$plusargs("require-entry");
		trace_init = $test$plusargs("trace-init");
		if (trace_init && !check_boot) $fatal(1, "Use +trace-init with +boot-lba=N");
		if (require_entry && !check_boot) $fatal(1, "Use +require-entry with +boot-lba=N");
		if (check_boot && !$test$plusargs("disk=")) $fatal(1, "Use +boot-lba=N with +disk");
		fast_ram = $test$plusargs("fast-ram");
		require_march = $test$plusargs("require-march");
		readback = $test$plusargs("readback");
		short_march = $test$plusargs("short-march");
		trace_boot = $test$plusargs("trace-boot");
		trace_egret = $value$plusargs("trace-egret=%d", egret_trace_start);
		short_delay = $test$plusargs("short-delay");
		short_adb_scan = $test$plusargs("short-adb-scan");
		short_select = $test$plusargs("short-select");
		if (short_delay && !short_march) $fatal(1, "Use +short-delay with +short-march");
		if (short_adb_scan && !short_march) $fatal(1, "Use +short-adb-scan with +short-march");
		if (short_select && !short_march) $fatal(1, "Use +short-select with +short-march");
		if (short_march && (!fast_ram || readback))
			$fatal(1, "Use +short-march with +fast-ram only");
		if (require_march && (fast_ram || short_march || readback))
			$fatal(1, "Use +require-march alone");
		if (!$value$plusargs("cycles=%d", limit))
			limit = short_march ? 35000000 : readback ? (fast_ram ? 23000000 : 73000000) :
			        require_march ? 65000000 : fast_ram ? 11000000 : 10300000;
		$display("MacClassicII startup, clock budget %0d", limit);
		if (!$value$plusargs("rom=%s", rom)) $fatal(1, "Missing +rom");
		#1;
		fd = $fopen(rom, "rb");
		if (!fd || $fread(dut.ram.mem, fd, 'h500000, 'h40000) != 524288)
			$fatal(1, "Cannot load Classic II ROM");
		$fclose(fd);
		if ({dut.ram.mem['h500000], dut.ram.mem['h500001]} != 32'h3193670e)
			$fatal(1, "Expected Classic II ROM 3193670E");
		if (fast_ram) begin
			$display("DIAGNOSTIC: bypass ROM checksum and chime in simulation");
			if (dut.ram.mem['h500000 + 'h464e6/2] != 16'h4efa ||
			    dut.ram.mem['h500000 + 'h46514/2] != 16'h4dfa)
				$fatal(1, "Unexpected POST instructions");
			dut.ram.mem['h500000 + 'h464e6/2] = 16'h6008; // BRA $464F0
			dut.ram.mem['h500000 + 'h46514/2] = 16'h600c; // BRA $46522
		end
		if (short_march) begin
			$display("DIAGNOSTIC: limit RAM march to 4096 bytes");
			if ({dut.ram.mem['h500000 + 'h46858/2], dut.ram.mem['h500000 + 'h4685a/2]} != 32'h92fc0078)
				$fatal(1, "Unexpected march setup");
			// LEA (4096-120,A0),A1 replaces SUBA.W #120,A1.
			dut.ram.mem['h500000 + 'h46858/2] = 16'h43e8;
			dut.ram.mem['h500000 + 'h4685a/2] = 16'h0f88;
		end
		if (short_delay) begin
			if ({dut.ram.mem['h500000 + 'h7a52/2], dut.ram.mem['h500000 + 'h7a54/2]} != 32'hc0fc01f4)
				$fatal(1, "Unexpected SCSI reset delay");
			$display("DIAGNOSTIC: reduce SCSI reset delay from D00.w * 500 to D00.w * 8");
			dut.ram.mem['h500000 + 'h7a54/2] = 16'd8;
		end
		if (short_adb_scan) begin
			if ({dut.ram.mem['h500000 + 'ha960/2], dut.ram.mem['h500000 + 'ha962/2],
			     dut.ram.mem['h500000 + 'ha964/2]} != 48'h177c00330162)
				$fatal(1, "Unexpected ADB collision pass count");
			$display("DIAGNOSTIC: limit ADB address collision checks to one pass");
			dut.ram.mem['h500000 + 'ha962/2] = 16'd2;
		end
		if (short_select) begin
			if ({dut.ram.mem['h500000 + 'h7860/2], dut.ram.mem['h500000 + 'h7862/2]} != 32'hc2f80b24)
				$fatal(1, "Unexpected SCSI selection poll setup");
			$display("DIAGNOSTIC: limit the SCSI target response poll to about 128 iterations");
			dut.ram.mem['h500000 + 'h7860/2] = 16'h727f; // MOVEQ #127,D1
			dut.ram.mem['h500000 + 'h7862/2] = 16'h4e71; // NOP
		end
		repeat (limit) begin
			#5;
			reset = cycles < 64;
			cpu = !cpu;
			clk = 1;
			#5 clk = 0;
			cycles++;
			if (require_march && march) break;
			if (readback && rewrites == 2) break;
		end
		$display("END cycles=%d pc=%h cfg=%h probes=%d pvia=%d screen=%d halted=%b",
			cycles, pc, dut.pvia_ram_config_out, probes, pvia, screens, dut.cpu030.cpu.dbg_halted);
		if (!pvia || screens < 10944 || dut.cpu030.cpu.dbg_halted)
			$fatal(1, "Startup did not fill the screen or CPU halted");
		if (!frame_ok) $fatal(1, "Missing complete checkerboard frame");
		if ((fast_ram || require_march || readback || short_march) && !(saw_c4 && march))
			$fatal(1, "Missing E4/C4 configuration or motherboard RAM test");
		if ((readback || short_march) && rewrites != 2) $fatal(1, "Missing first XOR");
		if (readback && {dut.ram.mem[0], dut.ram.mem[1]} != 32'hdb6db6db)
			$fatal(1, "First XOR not committed");
		if (short_march && (interrupts != 2 || !via_test)) $fatal(1, "Missing SCC POST or VIA test");
		if (short_march && !dispatched) $fatal(1, "Missing trap dispatch after POST");
		if (post_ram)
			$display("LOW MemTop=%h ROMBase=%h ScrnBase=%h SCSI=%0d IWM=%0d",
			         lowmem('h108), lowmem('h2ae), lowmem('h824), scsi, floppy);
		if (trace_boot) begin
			$display("BOOT delay exits=%0d D00.w=%h", delay_exits, dut.ram.mem['hd00/2]);
			if (short_delay && !delay_exits) $fatal(1, "Missing SCSI reset delay exit");
		end
		if (trace_egret)
			$display("ADB end wait=%b done=%b flag=%h seen=%b VIA IRQ entries=%0d VIA accesses=%0d handshake edges=%0d",
			         adb_wait, adb_done, flag_byte, flag_seen, via_services, via_events, handshake_events);
		if (check_boot && !boot_complete) $fatal(1, "Missing boot-block READ(10) completion");
		if (require_entry && !boot_executed) $fatal(1, "Missing boot-block execution");
		if (check_boot && !boot_executed) $display("BOOT entry not observed within clock budget");
		if (disk_fd) begin
			$display("DISK sectors read=%0d", disk_reads);
			if (!disk_reads) $fatal(1, "ROM did not read the SCSI disk within the clock budget");
			$fclose(disk_fd);
		end
		$finish;
	end

	assign selecting = dut.dc0.scsi.scsi_sel && !dut.dc0.scsi.icr[3] && dut.dc0.scsi.out_en;
	always @(posedge clk) begin
		prev_selecting <= selecting;
		if (trace_boot && selecting && !prev_selecting)
			$display("BOOT SCSI select at %0d ids=%h pc=%h", cycles, dut.dc0.scsi.scsi_bus_data, pc);
		if (trace_boot && !boot_search && pc == 'h40a01350) begin
			boot_search <= 1;
			$display("BOOT startup-device search at %0d", cycles);
		end
	end

	initial begin
		if ($value$plusargs("disk=%s", disk)) begin
			ram_writes = $test$plusargs("ram-writes");
			disk_fd = $fopen(disk, "rb");
			if (!disk_fd || $fseek(disk_fd, 0, 2)) $fatal(1, "Cannot open SCSI disk");
			disk_size = $ftell(disk_fd);
			if (!disk_size || disk_size[8:0] || disk_size > 64'h7fffffff)
				$fatal(1, "Expected a nonempty raw disk with whole 512-byte sectors below 2 GB");
			wait (cycles == 2000);
			@(negedge clk) disk_mounted = 1;
			@(negedge clk) disk_mounted = 0;
			$display("DISK SCSI ID 0 mounted, bytes=%0d", disk_size);
			forever begin
				int unsigned lba, key;
				bit writing;
				wait (sd_rd[0] || sd_wr[0]);
				writing = sd_wr[0];
				lba = sd_lba[0];
				if (writing && !ram_writes) $fatal(1, "Write requested on the read-only SCSI disk");
				if (lba >= (disk_size >> 9) || $fseek(disk_fd, lba * 512, 0))
					$fatal(1, "SCSI access outside disk at LBA %0d", lba);
				if (writing) $display("DISK RAM write LBA=%0d at %0d", lba, cycles);
				else if (disk_reads < 32 || check_boot)
					$display("DISK read LBA=%0d at %0d", lba, cycles);
				// Match sim_blkdevice.cpp's default sector latency.
				repeat (16000) @(negedge clk);
				disk_ack = 1;
				disk_buff_wr = !writing;
				for (int word_addr = 0; word_addr < 256; word_addr++) begin
					disk_buff_addr = word_addr[7:0];
					key = lba*256 + word_addr;
					disk_buff_data[15:8] = 8'($fgetc(disk_fd));
					disk_buff_data[7:0] = 8'($fgetc(disk_fd));
					if ($feof(disk_fd)) $fatal(1, "Truncated disk sector");
					if (ram_writes && shadow.exists(key)) disk_buff_data = shadow[key];
					if (!writing && check_boot && !boot_complete && lba - boot_lba < 2)
						blocks[(lba - boot_lba)*256 + word_addr] = disk_buff_data;
					@(negedge clk);
					// The target registers its buffer output on the rising edge.
					if (writing) begin
						if (trace_init && disk_buff_data != sd_buff_din[0])
							$display("INIT change lba=%0d offset=%0d %h->%h", lba, word_addr*2,
							         disk_buff_data, sd_buff_din[0]);
						shadow[key] = sd_buff_din[0];
					end
				end
				disk_buff_wr = 0;
				disk_ack = 0;
				if (!writing) disk_reads++;
			end
		end
	end

	// The driver can choose any word-aligned buffer in the 2 MB motherboard RAM.
	function automatic int boot_buffer();
		for (int base = 0; base <= 'h100000 - 512; base++) begin
			if (dut.ram.mem[base] == blocks[0]) begin
				int i;
				for (i = 1; i < 512; i++)
					if (dut.ram.mem[base+i] != blocks[i]) break;
				if (i == 512) return base*2;
			end
		end
		return -1;
	endfunction

	wire [2:0] phase = dut.dc0.scsi.target[0].target.phase;
	always @(posedge clk) begin
		if (trace_init && boot_executed && phase == dut.dc0.scsi.target[0].target.PHASE_MESSAGE_OUT &&
		    dut.dc0.scsi.target[0].target.message_sent && dut.dc0.scsi.target[0].target.cmd_read)
			$display("INIT read %0d cmd=%h lba=%0d sectors=%0d status=%h", cycles,
			         dut.dc0.scsi.target[0].target.cmd[0],
			         dut.dc0.scsi.target[0].target.cmd_read6 ? dut.dc0.scsi.target[0].target.lba6 :
			         dut.dc0.scsi.target[0].target.lba10,
			         dut.dc0.scsi.target[0].target.tlen, dut.dc0.scsi.target[0].target.status);
		if (check_boot && !boot_complete && phase == dut.dc0.scsi.target[0].target.PHASE_STATUS_OUT &&
		    dut.dc0.scsi.target[0].target.cmd[0] == 'h28 &&
		    dut.dc0.scsi.target[0].target.lba10 == boot_lba &&
		    dut.dc0.scsi.target[0].target.tlen10 == 2) begin
			if (dut.dc0.scsi.target[0].target.data_cnt != 1024 ||
			    dut.dc0.scsi.target[0].target.status != 0)
				$fatal(1, "Incomplete boot-block transfer");
			boot_data <= 1;
		end
		if (boot_data && phase == dut.dc0.scsi.target[0].target.PHASE_MESSAGE_OUT &&
		    dut.dc0.scsi.target[0].target.message_sent) begin
			int buffer_addr;
			buffer_addr = boot_buffer();
			if (buffer_addr < 0) $fatal(1, "Boot blocks missing from RAM");
			boot_data <= 0;
			boot_complete <= 1;
			$display("BOOT READ(10) complete at %0d LBA=%0d bytes=1024 RAM=%h", cycles, boot_lba, buffer_addr);
		end
	end

	wire [31:0] retired_pc = dut.cpu030.cpu.retire_pc;
	wire [15:0] retired_ir = dut.cpu030.cpu.retire_ir;
	always @(posedge cpu) begin
		if (trace_init && boot_executed && dut.cpu030.cpu.retire_valid)
			$display("INIT cpu %0d pc=%h ir=%h d0=%h d1=%h a0=%h a1=%h", cycles,
			         retired_pc, retired_ir, dut.cpu030.cpu.retire_regs[0 +: 32],
			         dut.cpu030.cpu.retire_regs[32 +: 32], dut.cpu030.cpu.retire_regs[8*32 +: 32],
			         dut.cpu030.cpu.retire_regs[9*32 +: 32]);
	end
	// LK header, then BRA.W relative to the displacement word at offset 4.
	always @(posedge cpu) begin
		if (boot_complete && !boot_executed && dut.cpu030.cpu.retire_valid) begin
			if (boot_branch && retired_pc == entry_pc + 2 + blocks[2] &&
			    retired_ir == blocks[2 + blocks[2]/2]) begin
				boot_executed <= 1;
				$display("BOOT entry retired at %0d branch=%h pc=%h ir=%h", cycles, entry_pc, retired_pc, retired_ir);
			end
			boot_branch <= retired_pc >= 2 && retired_pc < 'h200000 && blocks[0] == 'h4c4b &&
			               blocks[1] == 'h6000 && retired_ir == blocks[1] && blocks[2] < 1020 &&
			               lowmem(retired_pc - 2) == {blocks[0], blocks[1]} &&
			               lowmem(retired_pc + 2) == {blocks[2], blocks[3]};
			if (retired_ir == 'h6000) entry_pc <= retired_pc;
		end else if (boot_executed && trace_boot && dut.cpu030.cpu.retire_valid &&
		             retired_pc >= entry_pc && retired_pc < entry_pc + 1022 && entry_trace < 64) begin
			entry_trace++;
			$display("BOOT code %0d pc=%h ir=%h", cycles, retired_pc, retired_ir);
		end
	end

	// Sample settled outputs from the first full frame after the ROM fill.
	bit prev_vs, checking, frame_ok;
	int x, y;
	wire active = x >= 192 && y >= 28;
	wire white = active && (x[0] ^ y[0]);
	always @(negedge clk) begin
		if (dut.CE_PIXEL != cpu) $fatal(1, "Pixel cadence");
		if (dut.CE_PIXEL && !frame_ok) begin
			prev_vs <= dut.VGA_VS;
			if (checking || (screens >= 10944 && dut.VGA_VS && !prev_vs)) begin
				checking <= 1;
				if ({dut.VGA_HB,dut.VGA_VB,dut.VGA_HS,dut.VGA_VS,dut.VGA_DE} !==
				    {x < 192,y < 28,x >= 14 && x < 302,y < 4,active})
					$fatal(1, "Timing at %0d,%0d", x, y);
				if ({dut.VGA_R,dut.VGA_G,dut.VGA_B} !== {24{white}})
					$fatal(1, "Pixel at %0d,%0d", x, y);
				if (x == 1 && (y == 0 || y == 28) && dut.pvia.vbl_flag_n != (y == 28))
					$fatal(1, "VBL flag at line %0d", y);
				if (x == 703) begin
					x <= 0;
					y <= y + 1;
					if (y == 369) begin
						frame_ok <= 1;
						$display("PASS MacClassicII 512x342 checkerboard and VBL at %0d", cycles);
					end
				end else x <= x + 1;
			end
		end
	end

	always @(posedge clk) begin
		if (trace_egret && cycles >= egret_trace_start) begin
			egret_prev_pc <= pc;
			prev_handshake <= handshake;
			if (!adb_wait && pc == 'h40a0a8e6) begin
				adb_wait = 1;
				flag_addr = dut.cpu030.cpu.dbg_arch_regs[11*32 +: 32] + 'h15d;
				$display("ADB wait %0d flag address=%h", cycles, flag_addr);
			end
			if (adb_wait && !adb_done && pc == 'h40a0a8ee) begin
				adb_done = 1;
				$display("ADB wait exit %0d flag=%h", cycles, flag_byte);
			end
			if (pc == 'h40a14912 && pc != egret_prev_pc) via_services++;
			if (handshake != prev_handshake) begin
				handshake_events++;
				if (handshake_events <= 512)
					$display("ADB lines %0d pc=%h TIP/ACK/REQ=%b sr=%h mode=%h bit=%0d irq=%b",
					         cycles, pc, handshake, dut.dc0.via_sr_dbg_shift_reg, dut.dc0.via.acr[4:2],
					         dut.dc0.via_sr_dbg_bit_cnt, dut.dc0.viaIrq);
			end
			if (!dut._cpuAS && !acked && (!dut._cpuDTACK || dut.cpu030.vpa_ready)) begin
				if (dut.selectVIA && pc != 'h40a14908 &&
				    via_reg inside {4'h0, 4'ha, 4'hb, 4'hc, 4'hd, 4'he}) begin
					via_events++;
					if (via_events <= 1024)
						$display("ADB VIA %0d pc=%h reg=%h rw=%b data=%h TIP/ACK/REQ=%b",
						         cycles, pc, via_reg, dut._cpuRW, bus_data[15:8], handshake);
				end
				if (adb_wait && !adb_done && dut.selectRAM && flag_selected && addr[31:1] == flag_addr[31:1] &&
				    ((dut._cpuRW && pc == 'h40a0a8e6) || !dut._cpuRW) && (!flag_seen || flag_byte != flag_data)) begin
					flag_seen = 1;
					flag_byte = flag_data;
					$display("ADB flag %0d pc=%h rw=%b value=%h", cycles, pc, dut._cpuRW, flag_byte);
				end
				if (adb_wait && !adb_done && dut.selectRAM && !dut._cpuRW) begin
					if (pc == 'h40a151d8 && addr == flag_addr - 1)
						$display("ADB command %0d value=%h", cycles, bus_data[15:8]);
					if (addr == flag_addr + 5 && !dut._cpuUDS)
						$display("ADB scan count %0d pc=%h value=%h", cycles, pc, bus_data[15:8]);
				end
			end
		end
		if (trace_boot && post_ram && !in_boot_delay && pc == 'h40a07a5a) begin
			in_boot_delay <= 1;
			delay_start = cycles;
			if (delay_exits < 8)
				$display("BOOT delay entry at %0d D00.w=%h", cycles, dut.ram.mem['hd00/2]);
		end
		if (trace_boot && in_boot_delay && pc == 'h40a07a62) begin
			in_boot_delay <= 0;
			delay_exits++;
			if (delay_exits <= 8)
				$display("BOOT delay exit at %0d after %0d clocks", cycles, cycles - delay_start);
		end
		if (dut._cpuAS) acked <= 0;
		else if ((!dut._cpuDTACK || dut.cpu030.vpa_ready) && !acked) begin
			acked <= 1;
			if (trace_boot && post_ram && (dut.selectIWM && floppy_trace < 64 ||
			    dut.selectSCSI && (delay_exits ? scsi_trace_after < 80 : scsi_trace_before < 40))) begin
				if (dut.selectIWM) floppy_trace++;
				else if (delay_exits) scsi_trace_after++;
				else scsi_trace_before++;
				$display("BOOT %s %0d pc=%h addr=%h rw=%b data=%h",
				         dut.selectSCSI ? "SCSI" : " IWM", cycles, pc, addr, dut._cpuRW,
				         dut._cpuRW ? dut.cpu030.din : dut.cpuDataOut);
			end
			if (march && dut.selectRAM && rewrites < 2 && (readback || short_march)) begin
				if (!reads && !dut._cpuRW) begin
					if (addr != 'h800000 + filled*2 ||
					    dut.cpuDataOut != (filled%3 == 0 ? 16'h6db6 : filled%3 == 1 ? 16'hdb6d : 16'hb6db))
						$fatal(1, "Fill word %0d addr=%h data=%h", filled, addr, dut.cpuDataOut);
					filled++;
				end else if (dut._cpuRW) begin
					if (filled != (short_march ? 2048 : 1048566)) $fatal(1, "Fill length %0d", filled);
					$display("READ %d pc=%h addr=%h data=%h filled=%0d", cycles, pc, addr, dut.cpu030.din, filled);
					if (addr != 'h800000 + reads*2 || reads >= 2 ||
					    dut.cpu030.din != (reads ? 16'hdb6d : 16'h6db6))
						$fatal(1, "Bad RAM readback");
					reads++;
				end else begin
					$display("XOR %d pc=%h addr=%h data=%h", cycles, pc, addr, dut.cpuDataOut);
					if (reads != 2 || addr != 'h800000 + rewrites*2 ||
					    dut.cpuDataOut != (rewrites ? 16'hb6db : 16'hdb6d))
						$fatal(1, "Bad RAM rewrite");
					rewrites++;
				end
			end
		end
		in_handler <= pc == 'ha470e0;
		if (!in_handler && pc == 'ha470e0) begin
			interrupts++;
			if (interrupts > 2) $fatal(1, "Repeated SCC POST interrupt");
			$display("SCC POST interrupt %0d at %0d", interrupts, cycles);
		end
		if (pc == 'ha471ca) via_test <= 1;
		if (!post_ram && pc == 'ha46660) begin
			post_ram <= 1;
			$display("POST exit at %0d", cycles);
		end
		if (post_ram && !dispatched && pc == 'h40a09a04 && dut.pvia_ram_config_out == 'h24) begin
			dispatched <= 1;
			$display("TRAP dispatch at %0d", cycles);
		end
		if (pc == 'ha48eda) $fatal(1, "POST error at %0d", cycles);
		prev_as <= dut._cpuAS;
		overlay <= dut.memoryOverlayOn;
		configured <= dut.pvia_ram_configured;
		if (overlay != dut.memoryOverlayOn || configured != dut.pvia_ram_configured)
			$display("MAP %d pc=%h overlay=%b configured=%b cfg=%h", cycles, pc,
				dut.memoryOverlayOn, dut.pvia_ram_configured, dut.pvia_ram_config_out);
		if (prev_as && !dut._cpuAS) begin
			if (post_ram && dut.selectSCSI) scsi++;
			if (post_ram && dut.selectIWM) floppy++;
			transfers++;
			if (transfers <= 16)
				$display("BUS %d pc=%h addr=%h fc=%h", cycles, pc, addr, dut.cpuFC);
			if (dut.selectPseudoVIA) begin
				pvia++;
				if (addr == 'h50f26001 && !dut._cpuRW) begin
					if (dut.cpuDataOut[7:0] == 'he4) saw_e4 <= 1;
					if (saw_e4 && dut.cpuDataOut[7:0] == 'hc4) saw_c4 <= 1;
				end
				if (pvia <= 40 || !dut._cpuRW)
					$display("PV %d pc=%h addr=%h rw=%b out=%h", cycles, pc, addr, dut._cpuRW, dut.cpuDataOut);
			end
			if (addr[23:0] < 'ha00000 && !dut.selectROM && dut.cpuFC != 7) begin
				probes++;
				if (dut.selectRAM) ram_accesses++;
				if (probes <= 8 || (dut.selectRAM && ram_accesses <= 64) ||
				    (configured && addr[19:0] == 0))
					$display("RAM %d pc=%h addr=%h rw=%b out=%h ram=%b", cycles, pc, addr, dut._cpuRW, dut.cpuDataOut, dut.selectRAM);
				if (pc == 'ha4685e && addr == 'h800000 && !dut._cpuRW &&
				    dut.selectRAM && configured && !overlay && dut.pvia_ram_config_out == 'hc4)
					march <= 1;
			end
		end
		if (dut.vram_bram_we) begin
			if (screens < 10944 && (overlay || addr != 'h9f9a80 + 2*screens ||
			    dut.vram_bram_waddr != screens ||
			    dut.cpuDataOut != (screens[5] ? 16'h5555 : 16'haaaa)))
				$fatal(1, "Unexpected screen word %d at %h data=%h", screens, addr, dut.cpuDataOut);
			screens++;
			if (screens <= 8 || screens % 10944 == 0)
				$display("SCREEN %d pc=%h addr=%h data=%h count=%d", cycles, pc, addr, dut.cpuDataOut, screens);
		end
		if (cycles % 500000 == 0)
			$display("STATE %d pc=%h addr=%h cfg=%h", cycles, pc, addr, dut.pvia_ram_config_out);
	end
endmodule
