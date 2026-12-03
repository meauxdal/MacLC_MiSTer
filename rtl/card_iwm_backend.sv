// IIe card external 5.25 drives behind card_iwm_frontend.
// Up to two drives on enables 1 and 2. One IWM sequencer
// serves whichever drive is selected; each drive has its own WOZ image, track
// RAM and head.
// The read/write sequencer follows the Apple-II_MiSTer disk_ii_woz P6 model
// (IWM mode 0, Disk II compatible). The drive and WOZ engines are vendored in
// rtl/woz. They run from a fractional 14.318 MHz enable; the controllers run at
// clk so the hps_io buffer is served at full rate.
//
// control: [3:0] phases, [4] motor, [5] drive select, [6] q6, [7] q7,
//          [12:8] mode, [20:13] write data, [21] data write, [22] reset
// drive:   [7:0] data, [8] sense, [9] write busy, [10] underrun, [11] enabled
// SD ports are packed per drive, drive 1 in the low half.
// debug (status overlay only): [39:0] drive 1, [79:40] drive 2, each
//          {mounted, spinning, qtrack, sd_rd count, sd_ack count,
//          track load count}; [123:80] {enabled, phases, q7 q6,
//          nibble count, flux edge count} for the selected drive.
module card_iwm_backend #(
    parameter integer CLK_HZ = 32500000,
    parameter integer TRACK_ADDR_WIDTH = 13,
    parameter integer HOLD_TICKS = 14318182,
    parameter bit DRIVE2 = 1'b1
) (
    input wire clk,
    input wire cold_reset,
    input wire [22:0] control,
    output wire [11:0] drive,
    input wire write_protect,
    output wire active,
    output wire [127:0] debug,
    output wire [95:0] scan_debug, // drive 1 WOZ scan state, overlay rows 13-14

    output wire [63:0] sd_lba,
    output wire [1:0] sd_rd,
    output wire [1:0] sd_wr,
    input wire [1:0] sd_ack,
    input wire [12:0] sd_buff_addr, // [12:8] block in a multi-block read
    input wire [15:0] sd_buff_dout,
    output wire [31:0] sd_buff_din,
    output wire [11:0] sd_blk_cnt,  // blocks-1 per drive, drive 1 low
    input wire sd_buff_wr,
    input wire [1:0] img_mounted,
    input wire img_readonly,
    input wire [63:0] img_size
);
    localparam integer CE_HZ = 14318182;

    wire [3:0] phases = control[3:0];
    wire motor = control[4];
    wire drive2 = control[5];
    wire q6 = control[6];
    wire q7 = control[7];
    wire [4:0] mode = control[12:8];
    wire [7:0] cpu_data = control[20:13];
    wire cpu_load = control[21];
    wire seq_reset = control[22];

    // 14.318 MHz enable, exact on average.
    reg ce = 0;
    reg [31:0] ce_acc = 0;
    always @(posedge clk) begin
        if (ce_acc + CE_HZ >= CLK_HZ) begin
            ce <= 1;
            ce_acc <= ce_acc + CE_HZ - CLK_HZ;
        end else begin
            ce <= 0;
            ce_acc <= ce_acc + CE_HZ;
        end
    end

    // A data-register write is one clk wide; hold it for the next enable.
    reg load_pending = 0;
    reg [7:0] load_byte = 0;
    always @(posedge clk) begin
        if (seq_reset) load_pending <= 0;
        else if (cpu_load) begin
            load_pending <= 1;
            load_byte <= cpu_data;
        end else if (ce) load_pending <= 0;
    end

    // Enable holdover: one second after motor off unless mode bit 2 is set.
    // The IWM has one enable; the select line steers it to a drive.
    reg [23:0] hold = 0;
    always @(posedge clk) begin
        if (seq_reset || (!motor && mode[2])) hold <= 0;
        else if (motor) hold <= HOLD_TICKS[23:0];
        else if (ce && hold != 0) hold <= hold - 1'd1;
    end
    wire enabled = motor || hold != 0;

    reg write_bit = 0, write_strobe = 0;
    wire [1:0] flux_n, wp_n, mounted_n;
    wire [5:0] bit_timer_n [0:1];
    wire [7:0] timing_n [0:1];
    wire [31:0] bit_count_n [0:1];
    wire [8:0] qtrack_n [0:1];
    wire [7:0] track_id_n [0:1];
    wire [39:0] debug_n [0:1];
    wire [95:0] scan_n [0:1];

    genvar n;
    generate
        for (n = 0; n < (DRIVE2 ? 2 : 1); n = n + 1) begin : unit
            card_iwm_disk #(.TRACK_ADDR_WIDTH(TRACK_ADDR_WIDTH), .DRIVE(n)) disk (
                .clk(clk), .ce(ce), .cold_reset(cold_reset),
                .selected(drive2 == n), .enabled(enabled), .motor(motor),
                .phases(phases), .write_mode(q7), .write_bit(write_bit),
                .write_strobe(write_strobe), .write_protect(write_protect),
                .flux(flux_n[n]), .wp(wp_n[n]), .mounted(mounted_n[n]),
                .bit_timer(bit_timer_n[n]), .timing(timing_n[n]),
                .bit_count(bit_count_n[n]), .qtrack(qtrack_n[n]),
                .track_id(track_id_n[n]), .debug(debug_n[n]), .scan_debug(scan_n[n]),
                .sd_lba(sd_lba[32 * n +: 32]), .sd_rd(sd_rd[n]), .sd_wr(sd_wr[n]),
                .sd_ack(sd_ack[n]), .sd_buff_addr(sd_buff_addr),
                .sd_buff_dout(sd_buff_dout), .sd_buff_din(sd_buff_din[16 * n +: 16]),
                .sd_blk_cnt(sd_blk_cnt[6 * n +: 6]),
                .sd_buff_wr(sd_buff_wr), .img_mounted(img_mounted[n]),
                .img_readonly(img_readonly), .img_size(img_size)
            );
        end
        if (!DRIVE2) begin : absent_drive2
            assign {flux_n[1], mounted_n[1], bit_timer_n[1], timing_n[1],
                    bit_count_n[1], qtrack_n[1], track_id_n[1], debug_n[1], scan_n[1]} = '0;
            assign wp_n[1] = 1'b1;
            assign {sd_lba[63:32], sd_rd[1], sd_wr[1], sd_buff_din[31:16], sd_blk_cnt[11:6]} = '0;
        end
    endgenerate

    // The selected drive, for the sequencer and the benches.
    wire flux = flux_n[drive2];
    wire wp = wp_n[drive2];
    wire mounted = mounted_n[drive2];
    wire [5:0] bit_timer = bit_timer_n[drive2];
    wire [7:0] timing = timing_n[drive2];
    wire [31:0] bit_count = bit_count_n[drive2];
    wire [8:0] qtrack = qtrack_n[drive2];
    wire [7:0] track_id = track_id_n[drive2];

    // Write cells use a local timer from the same cell lookup as the drive.
    wire [5:0] cell_base;
    wire [9:0] cell_step;
    woz_cell525 cell_lut (
        .clk(clk), .timing(timing), .bit_count(bit_count), .cell_base(cell_base),
        .cell_step(cell_step), .half_base(), .half_step()
    );

    // Logic state sequencer, advanced once per enable.
    reg [7:0] sr = 0, sr_stall = 0;
    reg armed = 0, flux_seen = 0, prev_flux = 0;
    reg [3:0] stall = 0;
    reg [5:0] cell_timer = 6'd56;
    reg [9:0] cell_frac = 0;
    wire [9:0] frac_next = cell_frac + cell_step;
    wire flux_edge = flux && !prev_flux;
    // Read cells end on the drive's own timer so the window cannot drift.
    wire drive_cell_end = bit_timer == 6'd1;
    always @(posedge clk) if (ce) begin
        prev_flux <= flux;
        write_strobe <= 0;
        if (stall != 0) stall <= stall - 1'd1;
        if (seq_reset) begin
            sr <= 0;
            armed <= 0;
            stall <= 0;
            flux_seen <= 0;
            cell_timer <= 6'd56;
            cell_frac <= 0;
            write_bit <= 0;
        end else begin
            if (flux_edge) flux_seen <= 1;
            if (load_pending) begin
                // Bit 7 reaches the disk half a cell after the store.
                sr <= load_byte;
                cell_timer <= {1'b0, cell_base[5:1]};
                cell_frac <= 0;
                armed <= 0;
            end else if (q6 && !q7) begin
                sr <= {8{wp}};
                armed <= 0;
                if (drive_cell_end) flux_seen <= 0;
            end else if (q7 ? cell_timer == 6'd1 : drive_cell_end) begin
                flux_seen <= 0;
                if (q7) begin
                    if (frac_next >= 10'd1000) begin
                        cell_timer <= cell_base + 6'd1;
                        cell_frac <= frac_next - 10'd1000;
                    end else begin
                        cell_timer <= cell_base;
                        cell_frac <= frac_next;
                    end
                    write_bit <= sr[7];
                    write_strobe <= 1;
                    sr <= {sr[6:0], 1'b0};
                    armed <= 0;
                end else if (sr[7]) begin
                    // Hold until a pulse, then restart with it as the leading one.
                    if (!armed) armed <= flux_seen || flux_edge;
                    else begin
                        armed <= 0;
                        sr <= {6'b0, 1'b1, flux_seen || flux_edge};
                        sr_stall <= sr;
                        stall <= 4'd8;
                    end
                end else begin
                    sr <= {sr[6:0], flux_seen || flux_edge};
                    armed <= 0;
                end
            end else if (q7) cell_timer <= cell_timer - 1'd1;
        end
    end

    // TODO: latch, asynchronous handshake, fast and 8 MHz mode bits.
    wire [7:0] read_data = !DRIVE2 && drive2 && !q6 ? 8'd0 : stall != 0 ? sr_stall : sr;
    assign drive = {enabled, 1'b0, 1'b0, wp, read_data};
    assign active = enabled;

    // Overlay counters: whole nibbles reaching the read latch and flux edges
    // from the selected drive. Both wrap; only movement matters.
    reg sr7_d = 0;
    reg [15:0] nibble_count = 0, flux_count = 0;
    always @(posedge clk) begin
        sr7_d <= sr[7];
        if (sr[7] && !sr7_d && !q6 && !q7) nibble_count <= nibble_count + 1'd1;
        if (ce && flux_edge) flux_count <= flux_count + 1'd1;
    end
    assign debug = {4'b0, 3'b0, enabled, phases, 2'b0, q7, q6, nibble_count, flux_count,
                    debug_n[1], debug_n[0]};
    assign scan_debug = scan_n[0];
endmodule

// One 5.25 drive: WOZ image, track RAM, head and motor. Phases, motor and
// writes reach it only while it is selected.
module card_iwm_disk #(
    parameter integer TRACK_ADDR_WIDTH = 13,
    parameter integer DRIVE = 0
) (
    input wire clk,
    input wire ce,
    input wire cold_reset,
    input wire selected,
    input wire enabled,
    input wire motor,
    input wire [3:0] phases,
    input wire write_mode,
    input wire write_bit,
    input wire write_strobe,
    input wire write_protect,
    output wire flux,
    output wire wp,
    output wire mounted,
    output wire [5:0] bit_timer,
    output wire [7:0] timing,
    output wire [31:0] bit_count,
    output wire [8:0] qtrack,
    output wire [7:0] track_id,
    output wire [39:0] debug,
    output wire [95:0] scan_debug,

    output wire [31:0] sd_lba,
    output wire sd_rd,
    output wire sd_wr,
    input wire sd_ack,
    input wire [12:0] sd_buff_addr,
    input wire [15:0] sd_buff_dout,
    output reg [15:0] sd_buff_din,
    output wire [5:0] sd_blk_cnt,
    input wire sd_buff_wr,
    input wire img_mounted,
    input wire img_readonly,
    input wire [63:0] img_size
);
    localparam [23:0] SPINUP_TICKS = 24'd1000;

    // Spin-up glitch filter ahead of the drive model.
    wire powered = enabled && selected;
    reg spinning = 0;
    reg [9:0] spinup = 0;
    always @(posedge clk) begin
        if (cold_reset || !powered) begin
            spinning <= 0;
            spinup <= 0;
        end else if (ce && !spinning) begin
            if (spinup == SPINUP_TICKS[9:0]) spinning <= 1;
            else spinup <= spinup + 1'd1;
        end
    end

    // Mount pulse; a cold reset clears the controller, so re-pulse after it.
    // The read-only flag is shared by all slots; keep this drive's own copy.
    reg mounted_d = 0, reset_d = 0, mount = 0, remount = 0, media = 0;
    reg readonly = 0;
    always @(posedge clk) begin
        mounted_d <= img_mounted;
        reset_d <= cold_reset;
        if (!mounted_d && img_mounted) begin
            media <= img_size != 0;
            readonly <= img_readonly;
        end
        if (cold_reset) begin
            mount <= 0;
            remount <= 0;
        end else if (reset_d) remount <= media;
        else if (!mounted_d && img_mounted) begin
            if (mount) begin
                mount <= 0;
                remount <= img_size != 0;
            end else mount <= img_size != 0;
        end else if (remount) begin
            mount <= 1;
            remount <= 0;
        end
    end

    // hps_io is 16 bits wide, low byte first; the controller takes bytes.
    // The buffer bus is shared by all slots; the controller gates on sd_ack.
    // Track reads ask for several blocks at once; [12:8] is the block within
    // the request and travels with the byte address. Writes are single-block.
    reg [1:0] wr_phase = 0;
    reg [7:0] wr_addr = 0;
    reg [4:0] wr_blk = 0;
    reg [15:0] wr_word = 0;
    reg [2:0] rd_step = 3'd4;
    reg [7:0] rd_addr = 0;
    reg [7:0] rd_lo = 0;
    wire [7:0] ctrl_din;
    always @(posedge clk) begin
        if (sd_buff_wr) begin
            wr_phase <= 2'd1;
            wr_addr <= sd_buff_addr[7:0];
            wr_blk <= sd_buff_addr[12:8];
            wr_word <= sd_buff_dout;
        end else if (wr_phase != 0) wr_phase <= wr_phase == 2'd1 ? 2'd2 : 2'd0;
        // Fetch even then odd byte; the controller's output lags its address by two clocks.
        if (rd_step != 3'd4) rd_step <= rd_step + 1'd1;
        else if (rd_addr != sd_buff_addr[7:0]) begin
            rd_addr <= sd_buff_addr[7:0];
            rd_step <= 0;
        end
        if (rd_step == 3'd2) rd_lo <= ctrl_din;
        if (rd_step == 3'd3) sd_buff_din <= {ctrl_din, rd_lo};
    end
    wire [8:0] ctrl_addr = wr_phase != 0 ? {wr_addr, wr_phase == 2'd2} :
                           {rd_step == 3'd4 ? sd_buff_addr[7:0] : rd_addr, rd_step == 3'd1};
    wire [7:0] ctrl_dout = wr_phase == 2'd2 ? wr_word[15:8] : wr_word[7:0];
    wire ctrl_wr = wr_phase != 0;

    wire load_done, is_flux, ctrl_wp;
    wire [15:0] bram_addr, write_addr;
    wire [7:0] write_byte, bit_data;
    wire write_we;
    wire [31:0] flux_size, flux_ticks;

    // The drive saw a registered track RAM at 14 MHz; present it one enable late.
    reg [7:0] bit_data_ce = 0;
    always @(posedge clk) if (ce) bit_data_ce <= bit_data;

    // Controller pulses last one clk; hold them until the drive samples.
    reg load_pending_ce = 0;
    always @(posedge clk) begin
        if (ce) load_pending_ce <= 0;
        else if (load_done) load_pending_ce <= 1;
    end

    // The head model rests two quarter-tracks above the TMAP index.
    assign track_id = qtrack >= 9'd2 ? qtrack[7:0] - 8'd2 : 8'd0;
    wire motor_here = spinning && mounted;
    wire [1:0] id = DRIVE;

    flux_drive drive_model (
        .IS_35_INCH(1'b0), .DRIVE_ID(id), .CLK_14M(clk), .CE_14M(ce), .RESET(cold_reset),
        .PHASES(selected ? phases : 4'b0), .IMMEDIATE_PHASES(selected ? phases : 4'b0),
        .LATCHED_SENSE_REG(3'b0), .IWM_MODE(5'b0), .MOTOR_ON(motor_here),
        .SW_MOTOR_ON(motor && selected), .DISKREG_SEL(1'b0), .SEL35(1'b0),
        .DRIVE_SELECT(id[0]), .DRIVE_SLOT(id[0]), .DISK_MOUNTED(mounted),
        .DISK_WP(ctrl_wp || readonly || write_protect || !mounted), .DOUBLE_SIDED(1'b0),
        .FLUX_TRANSITION(flux), .STEP_EVENT(), .TRACK0_EVENT(), .WRITE_PROTECT(wp),
        .SENSE(), .DISK_SWITCHED_OUT(), .STEP_BUSY_OUT(), .STEP_DIR_OUT(),
        .MOTOR_ON_SENSE_OUT(), .AT_TRACK0_OUT(), .MOTOR_SPINNING(), .DRIVE_READY(),
        .TRACK(), .HEAD_QTRACK(qtrack), .EJECT_REQ(), .BIT_POSITION(),
        .BIT_TIMER_OUT(bit_timer), .TRACK_BIT_COUNT(bit_count), .TRACK_LOADED(mounted),
        .TRACK_LOAD_COMPLETE(load_done || load_pending_ce), .BRAM_ADDR(bram_addr),
        .BRAM_DATA(bit_data_ce), .OPTIMAL_BIT_TIMING(timing), .IS_FLUX_TRACK(is_flux),
        .FLUX_DATA_SIZE(flux_size), .FLUX_TOTAL_TICKS(flux_ticks),
        .WRITE_BIT(write_bit), .WRITE_STROBE(write_strobe && selected),
        .WRITE_MODE(write_mode && selected),
        .WRITE_BYTE_OUT(write_byte), .WRITE_WE_OUT(write_we), .WRITE_ADDR_OUT(write_addr),
        .SD_TRACK_REQ(), .SD_TRACK_STROBE(), .SD_TRACK_ACK(1'b0), .CHUNK_RELOAD_REQ(),
        .CHUNK_NEEDED(), .CHUNK_LOADED(2'b00), .CHUNK_LOADING(1'b0)
    );

    woz_floppy_controller #(.IS_35_INCH(0), .BRAM_ADDR_WIDTH(TRACK_ADDR_WIDTH)) controller (
        .clk(clk), .reset(cold_reset),
        .sd_lba(sd_lba), .sd_rd(sd_rd), .sd_wr(sd_wr), .sd_ack(sd_ack),
        .sd_buff_addr(ctrl_addr), .sd_buff_blk(wr_blk), .sd_blk_cnt(sd_blk_cnt),
        .sd_buff_dout(ctrl_dout), .sd_buff_din(ctrl_din),
        .sd_buff_wr(ctrl_wr), .img_mounted(mount), .img_readonly(readonly),
        .img_size(img_size), .track_id(track_id), .ready(), .disk_mounted(mounted),
        .busy(), .active(spinning), .bit_count(bit_count), .bit_addr(bram_addr),
        .stable_side(1'b0), .bit_data(bit_data), .bit_data_in(write_byte),
        .bit_we(write_we), .bit_wr_addr(write_addr), .track_load_complete(load_done),
        .is_flux_track(is_flux), .flux_data_size(flux_size), .flux_total_ticks(flux_ticks),
        .track_data_valid(), .disk_type_mismatch(), .disk_write_protected(ctrl_wp),
        .optimal_bit_timing(timing), .dbg_load_sum(), .dbg_load_bytes(), .dbg_load_blocks(),
        .dbg_scan(scan_debug)
    );

    // Overlay counters: SD requests, SD acks and finished track loads.
    reg sd_rd_d = 0, sd_ack_d = 0;
    reg [7:0] rd_count = 0, ack_count = 0, load_count = 0;
    always @(posedge clk) begin
        sd_rd_d <= sd_rd;
        sd_ack_d <= sd_ack;
        if (sd_rd && !sd_rd_d) rd_count <= rd_count + 1'd1;
        if (sd_ack && !sd_ack_d) ack_count <= ack_count + 1'd1;
        if (load_done) load_count <= load_count + 1'd1;
    end

    // Sticky write-path flags for the overlay, cleared by a new mount. Each
    // marks how far a write got: q7 seen while selected, a write cell
    // strobed, a strobe refused by write protect, a track RAM byte written,
    // and a write-back request to the SD.
    reg seen_q7 = 0, seen_strobe = 0, seen_wp_block = 0;
    reg seen_we = 0, seen_sd_wr = 0;
    always @(posedge clk) begin
        if (!mounted_d && img_mounted) begin
            seen_q7 <= 0;
            seen_strobe <= 0;
            seen_wp_block <= 0;
            seen_we <= 0;
            seen_sd_wr <= 0;
        end else begin
            if (write_mode && selected) seen_q7 <= 1;
            if (write_strobe && write_mode && selected) begin
                seen_strobe <= 1;
                if (wp) seen_wp_block <= 1;
            end
            if (write_we) seen_we <= 1;
            if (sd_wr) seen_sd_wr <= 1;
        end
    end
    // Top byte as hex: high digit = {q7, strobe, wp block, mounted},
    // low digit = {write RAM, SD write, read-only latch, spinning}.
    assign debug = {seen_q7, seen_strobe, seen_wp_block, mounted,
                    seen_we, seen_sd_wr, readonly, spinning,
                    qtrack[7:0], rd_count, ack_count, load_count};
endmodule
