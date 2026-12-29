// Play and write the bit cells of a MOOF image in the drive's SDRAM window.
//
// The head walks the track one 16-bit word at a time, so that a changed word
// can go back whole: the SDRAM download port has no byte lanes. A written bit
// replaces the cell under the head as the head leaves it, so writes keep the
// track's own cell cadence and length and cannot drift against it.
//
// GCR: the IWM's data register is `gcr_buf`, with the shifter behind it, so
// the CPU has a whole byte time to supply the next byte. An empty register at
// the end of a byte is an underrun and stops the write, as on the chip.
// MFM: `valid` asks swim.v's write engine for a byte every 16 cells, and the
// answer is encoded here with its clock bits, or as an A1/C2 mark.
//
// A track with no bitstream (blank or flux only) has nowhere to put a write.
// Its cells still pass, so that the driver's write ends rather than hangs.
module floppy_moof (
    input             clk,
    input             cep,         // floppy bit-cell clock enable, approximately 8 MHz
    input             active,
    input             spinning,
    input       [6:0] track,
    input             side,
    input      [22:0] image_bytes,
    input             hd_mfm,
    output reg [21:0] addr,
    input             slot_busy,
    input             rd_ack,
    input       [7:0] rd_data,
    output reg  [7:0] data,
    output reg        valid,       // a byte read; in an MFM write, a byte wanted
    output            index,
    output reg        mark,
    output reg        crc_zero,

    // writing
    input             unlocked,
    input             gcr_wr,      // LEVEL: IWM write mode, on this drive
    input             gcr_stb,     // 1 clk: the CPU wrote the data register
    input       [7:0] gcr_byte,
    output reg        gcr_full,    // the data register is waiting its turn
    output reg        gcr_underrun,
    input             mfm_wr,      // LEVEL: the ISM is writing, on this drive
    input             mfm_stb,     // 1 clk: the byte `valid` asked for
    input       [7:0] mfm_wdata,
    input             mfm_wmark,

    // changed words to SDRAM: the same port and LEVEL handshake as
    // floppy_write_committer
    output reg [21:0] wr_addr,     // image byte offset of the even byte
    output reg [15:0] wr_data,
    output reg        wr_req,
    input             wr_ack,
    output reg        commit_done, // 1 clk: this block is ready for the card
    output reg [21:0] commit_addr,
    output            busy
);

localparam IDLE = 4'd0, TIMING = 4'd1, MAP = 4'd2,
           BLOCK_LO = 4'd3, BLOCK_HI = 4'd4, BITS_LO = 4'd5,
           BITS_MID = 4'd6, BITS_HI = 4'd7, BITS_TOP = 4'd8,
           CHECK_TRACK = 4'd9, FIRST_WORD = 4'd10, PLAY = 4'd11,
           BLANK = 4'd12;
reg [3:0] state;
reg [7:0] timing, cell_ticks, track_index;
reg [15:0] start_block;
reg [19:0] bit_count, bit_index;
reg [6:0] current_track;
reg current_side, seek;
reg rd_pending, rd_armed, rd_valid;
reg [7:0] rd_byte;
reg [15:0] current_word, next_word;
reg next_valid, fetch_next, fetch_low;
reg [6:0] shift;

wire [21:0] track_base = {start_block[12:0], 9'd0};
wire [21:0] word_addr = track_base + {5'd0, bit_index[19:4], 1'b0};
wire [19:0] advanced_bit = bit_index + 20'd1;
wire at_end = advanced_bit == bit_count;
wire at_boundary = at_end || bit_index[3:0] == 4'd15;
wire [16:0] word_after = {1'b0, bit_index[19:4]} + 17'd1;
wire [15:0] next_index = {word_after, 4'd0} >= {1'b0, bit_count} ? 16'd0 : word_after[15:0];
wire [21:0] next_addr = track_base + {5'd0, next_index, 1'b0};
wire [22:0] track_end = {1'b0, track_base} + (({3'd0, bit_count} + 23'd7) >> 3);
wire [3:0] bit_place = 4'd15 - bit_index[3:0];
wire [7:0] shifted = {shift, current_word[bit_place]};

// --- the write: one bit per cell, from whichever shifter is running
reg [7:0] gcr_buf, gcr_shift;
reg [3:0] gcr_left;               // cells left in this byte
reg gcr_run, gcr_stopped, gcr_wr_d;
reg [15:0] mfm_wshift;
reg [4:0] mfm_left;               // cells left in this byte's 16
reg mfm_run, mfm_loaded, mfm_last;
wire write_run = gcr_run || (mfm_run && mfm_loaded);
wire write_bit = gcr_run ? gcr_shift[7] : mfm_wshift[15];
wire patch = write_run && unlocked;

reg dirty;                        // current_word differs from SDRAM
reg wq_valid;                     // one changed word waiting for the port
reg [21:0] wq_addr;
reg [15:0] wq_data;
reg [15:0] patched;
always @* begin
    patched = current_word;
    if (patch) patched[bit_place] = write_bit;
end

// The head stalls rather than drop a word if a fetch or a write-back is late.
wire moved = track != current_track || side != current_side;
wire on_track = state == PLAY && !seek && !moved;
wire cell_end = on_track && spinning && cell_ticks == timing - 8'd1 &&
                (!at_boundary || (next_valid && !(wq_valid && (dirty || patch))));
reg [3:0] blank_ticks;
wire blank_cells = !seek && !moved && (state == BLANK || (state == PLAY && !spinning));
wire blank_end = blank_cells && blank_ticks == (hd_mfm ? 4'd7 : 4'd15);
wire write_cell = cell_end || blank_end;

localparam W_IDLE = 2'd0, W_CRC0 = 2'd1, W_CRC1 = 2'd2, W_WORD = 2'd3;
reg [1:0] wstate;
reg crc_cleared;                  // the header's CRC no longer holds
reg block_dirty;
reg [12:0] block;                 // of the last word written back
assign busy = gcr_run || mfm_run || dirty || wq_valid || block_dirty || wstate != W_IDLE;

function [15:0] mfm_encode(input [7:0] value, input last);
    reg previous;
    integer n;
    begin
        previous = last;
        for (n = 7; n >= 0; n = n-1) begin
            mfm_encode[2*n+1] = !(previous || value[n]);
            mfm_encode[2*n] = value[n];
            previous = value[n];
        end
    end
endfunction

reg [14:0] mfm_shift;
reg [3:0] mfm_phase;
reg mfm_aligned, last_mark;
reg [15:0] mfm_crc;
wire [15:0] mfm_word = {mfm_shift, shifted[0]};
wire mfm_mark = mfm_word == 16'h4489;
wire mfm_sync = mfm_mark || mfm_word == 16'h5224;
wire [7:0] mfm_data = {mfm_word[14], mfm_word[12], mfm_word[10], mfm_word[8],
                       mfm_word[6], mfm_word[4], mfm_word[2], mfm_word[0]};
wire mfm_byte = mfm_aligned && mfm_phase == 4'd15;
wire [15:0] mfm_crc_seed = mfm_mark && !last_mark ? 16'hffff : mfm_crc;
assign index = active && spinning && hd_mfm && state == PLAY && !seek &&
               bit_index < 20'd2048;

function [15:0] crc16(input [15:0] seed, input [7:0] byte_data);
    reg [15:0] crc;
    integer n;
    begin
        crc = seed;
        for (n = 7; n >= 0; n = n-1)
            crc = (crc << 1) ^ ((crc[15] ^ byte_data[n]) ? 16'h1021 : 16'd0);
        crc16 = crc;
    end
endfunction
wire [15:0] mfm_crc_next = crc16(mfm_crc_seed, mfm_data);

task issue(input [21:0] byte_addr);
    begin
        addr <= byte_addr;
        rd_pending <= 1'b1;
        rd_armed <= !slot_busy;
        rd_valid <= 1'b0;
    end
endtask

task restart_framing;
    begin
        shift <= 0;
        mfm_shift <= 0;
        mfm_phase <= 0;
        mfm_aligned <= 0;
        last_mark <= 0;
        mfm_crc <= 16'hffff;
    end
endtask

always @(posedge clk) begin
    if (!active) begin
        state <= IDLE;
        addr <= 0;
        rd_pending <= 0;
        rd_armed <= 0;
        rd_valid <= 0;
        bit_index <= 0;
        cell_ticks <= 0;
        blank_ticks <= 0;
        current_track <= 0;
        current_side <= 0;
        seek <= 1;
        valid <= 0;
        data <= 0;
        mark <= 0;
        crc_zero <= 0;
        restart_framing();
        next_valid <= 0;
        fetch_next <= 0;
        fetch_low <= 0;
        gcr_full <= 0;
        gcr_underrun <= 0;
        gcr_run <= 0;
        gcr_stopped <= 0;
        gcr_wr_d <= 0;
        mfm_run <= 0;
        mfm_loaded <= 0;
        mfm_last <= 0;
        dirty <= 0;
        wq_valid <= 0;
        wstate <= W_IDLE;
        wr_req <= 0;
        crc_cleared <= 0;
        block_dirty <= 0;
        commit_done <= 0;
    end else begin
        // --- write-back, on every clk: commit_done is one clk wide
        commit_done <= 0;
        gcr_wr_d <= gcr_wr;
        case (wstate)
            W_IDLE:
                if (wq_valid) wstate <= crc_cleared ? W_WORD : W_CRC0;
                else if (block_dirty && !dirty && !gcr_run && !mfm_run) begin
                    commit_done <= 1;
                    commit_addr <= {block, 9'd0};
                    block_dirty <= 0;
                end
            // The first write clears the header's CRC32 (bytes 8 to 11). Zero
            // means "not computed"; the old value would now be wrong.
            W_CRC0, W_CRC1:
                if (!wr_req) begin
                    wr_addr <= wstate == W_CRC0 ? 22'd8 : 22'd10;
                    wr_data <= 0;
                    wr_req <= 1;
                end else if (wr_ack) begin
                    wr_req <= 0;
                    if (wstate == W_CRC0) wstate <= W_CRC1;
                    else begin
                        wstate <= W_WORD;
                        crc_cleared <= 1;
                        commit_done <= 1;
                        commit_addr <= 0;
                    end
                end
            W_WORD:
                if (!wr_req) begin
                    wr_addr <= wq_addr;
                    wr_data <= wq_data;
                    wr_req <= 1;
                end else if (wr_ack) begin
                    wr_req <= 0;
                    wq_valid <= 0;
                    // The head has left the last block: send it to the card.
                    if (block_dirty && block != wq_addr[21:9]) begin
                        commit_done <= 1;
                        commit_addr <= {block, 9'd0};
                    end
                    block <= wq_addr[21:9];
                    block_dirty <= 1;
                    wstate <= W_IDLE;
                end
        endcase

        if (cep) begin
            valid <= 0;
            if (rd_pending) begin
                if (!slot_busy) rd_armed <= 1;
                if (rd_armed && rd_ack) begin
                    rd_byte <= rd_data;
                    rd_valid <= 1;
                    rd_pending <= 0;
                end
            end

            blank_ticks <= (blank_cells && !blank_end) ? blank_ticks + 4'd1 : 4'd0;

            if (moved) begin
                current_track <= track;
                current_side <= side;
                restart_framing();
                seek <= 1;
            end else if (seek && !rd_pending && !dirty) begin
                // Retire the previous track's fetch before reusing the port.
                seek <= 0;
                next_valid <= 0;
                fetch_next <= 0;
                fetch_low <= 0;
                issue(22'd24); // INFO optimal bit timing in 125 ns units
                state <= TIMING;
            end else if (!seek) begin
                case (state)
                    TIMING: if (rd_valid) begin
                        timing <= rd_byte == 0 ? 8'd16 : rd_byte;
                        issue(22'd88 + {14'd0, current_track, current_side});
                        state <= MAP;
                    end
                    MAP: if (rd_valid) begin
                        if (rd_byte >= 8'd160) state <= BLANK;
                        else begin
                            track_index <= rd_byte;
                            issue(22'd256 + {11'd0, rd_byte, 3'b000});
                            state <= BLOCK_LO;
                        end
                    end
                    BLOCK_LO: if (rd_valid) begin
                        start_block[7:0] <= rd_byte;
                        issue(22'd257 + {11'd0, track_index, 3'b000});
                        state <= BLOCK_HI;
                    end
                    BLOCK_HI: if (rd_valid) begin
                        start_block[15:8] <= rd_byte;
                        issue(22'd260 + {11'd0, track_index, 3'b000});
                        state <= BITS_LO;
                    end
                    BITS_LO: if (rd_valid) begin
                        bit_count[7:0] <= rd_byte;
                        issue(22'd261 + {11'd0, track_index, 3'b000});
                        state <= BITS_MID;
                    end
                    BITS_MID: if (rd_valid) begin
                        bit_count[15:8] <= rd_byte;
                        issue(22'd262 + {11'd0, track_index, 3'b000});
                        state <= BITS_HI;
                    end
                    BITS_HI: if (rd_valid) begin
                        bit_count[19:16] <= rd_byte[3:0];
                        if (rd_byte[7:4] != 0) state <= BLANK;
                        else begin
                            issue(22'd263 + {11'd0, track_index, 3'b000});
                            state <= BITS_TOP;
                        end
                    end
                    BITS_TOP: if (rd_valid) state <= rd_byte == 0 ? CHECK_TRACK : BLANK;
                    CHECK_TRACK: begin
                        if (bit_count == 0 || start_block < 16'd3 ||
                            start_block >= 16'd8192 || track_end > image_bytes)
                            state <= BLANK;
                        else begin
                            // Preserve the head position when it fits the new track.
                            if (bit_index >= bit_count) bit_index <= 0;
                            rd_valid <= 0;
                            state <= FIRST_WORD;
                        end
                    end
                    FIRST_WORD: if (rd_valid) begin
                        if (!fetch_low) begin
                            current_word[15:8] <= rd_byte;
                            issue(word_addr + 22'd1);
                            fetch_low <= 1;
                        end else begin
                            current_word[7:0] <= rd_byte;
                            fetch_low <= 0;
                            issue(next_addr);
                            cell_ticks <= 0;
                            state <= PLAY;
                        end
                    end else if (!rd_pending)
                        issue(word_addr);
                    PLAY: begin
                        if (rd_valid) begin
                            rd_valid <= 0;
                            if (!fetch_low) begin
                                next_word[15:8] <= rd_byte;
                                issue({addr[21:1], 1'b1});
                                fetch_low <= 1;
                            end else begin
                                next_word[7:0] <= rd_byte;
                                next_valid <= 1;
                                fetch_low <= 0;
                            end
                        end
                        if (fetch_next) begin
                            issue(next_addr);
                            fetch_next <= 0;
                        end
                        if (spinning && cell_ticks != timing - 8'd1)
                            cell_ticks <= cell_ticks + 8'd1;
                        if (cell_end) begin
                            if (write_run || mfm_run) restart_framing();
                            else if (hd_mfm) begin
                                mfm_shift <= mfm_word[14:0];
                                mfm_phase <= mfm_phase + 1'b1;
                                if (mfm_sync || mfm_byte) begin
                                    data <= mfm_data;
                                    valid <= !mfm_wr;
                                    mark <= mfm_mark;
                                    crc_zero <= !mfm_sync && mfm_crc_next == 0;
                                    mfm_phase <= 0;
                                    mfm_aligned <= 1;
                                    last_mark <= mfm_mark;
                                    mfm_crc <= mfm_crc_next;
                                end
                            end else begin
                                // The first one reaching the high bit frames a GCR byte.
                                shift <= shifted[7] ? 7'd0 : shifted[6:0];
                                if (shifted[7]) begin
                                    data <= shifted;
                                    valid <= 1;
                                end
                            end
                            cell_ticks <= 0;
                            bit_index <= at_end ? 20'd0 : advanced_bit;
                            if (at_boundary) begin
                                if (dirty || patch) begin
                                    wq_valid <= 1;
                                    wq_addr <= word_addr;
                                    wq_data <= patched;
                                end
                                dirty <= 0;
                                current_word <= next_word;
                                next_valid <= 0;
                                fetch_next <= 1;
                            end else begin
                                current_word <= patched;
                                dirty <= dirty || patch;
                            end
                        end
                    end
                    default: ; // idle, unmapped or a track without a usable bitstream
                endcase
            end

            // The write is over, or the head is leaving the track: the word
            // under it goes back now. A boundary above has queued its own.
            if (dirty && !wq_valid && !cell_end &&
                (seek || moved || !(gcr_run || mfm_run))) begin
                wq_valid <= 1;
                wq_addr <= word_addr;
                wq_data <= current_word;
                dirty <= 0;
            end

            // --- GCR: data register -> shifter -> head
            if (!gcr_wr) begin
                gcr_run <= 0;
                gcr_stopped <= 0;
                gcr_full <= 0;
            end else if (write_cell) begin
                if (gcr_run && gcr_left != 4'd1) begin
                    gcr_shift <= {gcr_shift[6:0], 1'b0};
                    gcr_left <= gcr_left - 4'd1;
                end else if (gcr_full && !gcr_stopped) begin
                    gcr_shift <= gcr_buf;
                    gcr_left <= 4'd8;
                    gcr_run <= 1;
                    gcr_full <= 0;
                end else if (gcr_run) begin
                    gcr_run <= 0;
                    gcr_stopped <= 1;
                    gcr_underrun <= 1;
                end
            end

            // --- MFM: a byte that has begun is finished even if the ISM has
            // stopped, so the last one is never cut short.
            if (write_cell && hd_mfm) begin
                if (mfm_run && mfm_loaded && mfm_left != 5'd1) begin
                    mfm_wshift <= {mfm_wshift[14:0], 1'b0};
                    mfm_left <= mfm_left - 5'd1;
                end else if (mfm_wr && !(mfm_run && !mfm_loaded)) begin
                    mfm_run <= 1;
                    mfm_loaded <= 0;
                    mfm_left <= 5'd16;
                    valid <= 1;
                    mark <= 0;
                    crc_zero <= 0;
                end else
                    mfm_run <= 0;     // stopped, or no byte came in time
            end
        end

        if (gcr_wr && !gcr_wr_d) gcr_underrun <= 0;
        // After the cep step, so that a byte arriving on a cep clk is kept.
        if (gcr_stb) begin
            gcr_buf <= gcr_byte;
            gcr_full <= 1;
        end
        if (mfm_stb && mfm_run && !mfm_loaded) begin
            mfm_wshift <= !mfm_wmark ? mfm_encode(mfm_wdata, mfm_last) :
                          mfm_wdata == 8'hc2 ? 16'h5224 : 16'h4489;
            mfm_last <= mfm_wdata[0];
            mfm_loaded <= 1;
        end
    end
end
endmodule

// First-block recognition uses the same signature and disk types as Mac Plus.
module moof_header (
    input             clk,
    input             clear,
    input             write_word,
    input       [7:0] word_addr,
    input      [15:0] word_data,   // HPS order: even byte in the low lane
    input      [63:0] file_size,
    output            signature,
    output            valid,
    output            double_sided,
    output            hd_mfm,
    output            locked       // captured from a write-protected disk
);
reg [3:0] magic;
reg [7:0] disk_type;
reg protect;
always @(posedge clk) begin
    if (clear) begin
        magic <= 0;
        disk_type <= 0;
        protect <= 0;
    end
    if (write_word) begin
        case (word_addr)
            8'd0: magic[0] <= word_data == 16'h4f4d;
            8'd1: magic[1] <= word_data == 16'h464f;
            8'd2: magic[2] <= word_data == 16'h0aff;
            8'd3: magic[3] <= word_data == 16'h0a0d;
            8'd10: disk_type <= word_data[15:8];
            8'd11: protect <= |word_data[7:0];
            default: ;
        endcase
    end
end
assign signature = &magic;
assign locked = protect;
assign hd_mfm = disk_type == 8'd3;
assign double_sided = disk_type == 8'd2 || hd_mfm;
assign valid = signature && (disk_type == 8'd1 || double_sided) &&
               file_size >= 64'd1536 && file_size <= 64'd4194304;
endmodule
