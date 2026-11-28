// Play GCR bit cells from a MOOF image in the drive's SDRAM window.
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
    output reg        valid,
    output            index,
    output reg        mark,
    output reg        crc_zero
);

localparam IDLE = 4'd0, TIMING = 4'd1, MAP = 4'd2,
           BLOCK_LO = 4'd3, BLOCK_HI = 4'd4, BITS_LO = 4'd5,
           BITS_MID = 4'd6, BITS_HI = 4'd7, BITS_TOP = 4'd8,
           CHECK_TRACK = 4'd9, FIRST_BYTE = 4'd10, PLAY = 4'd11,
           BLANK = 4'd12;
reg [3:0] state;
reg [7:0] timing, cell_ticks, track_index;
reg [15:0] start_block;
reg [19:0] bit_count, bit_index;
reg [6:0] current_track;
reg current_side, seek;
reg rd_pending, rd_armed, rd_valid;
reg [7:0] rd_byte, current_byte, next_byte;
reg next_valid, fetch_next;
reg [6:0] shift;

wire [21:0] track_base = {start_block[12:0], 9'd0};
wire [19:0] advanced_bit = bit_index + 20'd1;
wire at_end = advanced_bit == bit_count;
wire at_boundary = at_end || bit_index[2:0] == 3'd7;
wire [16:0] next_index = ({bit_index[19:3] + 17'd1, 3'b000} >= bit_count)
                        ? 17'd0 : bit_index[19:3] + 17'd1;
wire [22:0] track_end = {1'b0, track_base} + (({3'd0, bit_count} + 23'd7) >> 3);
wire [7:0] shifted = {shift, current_byte[3'd7 - bit_index[2:0]]};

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

always @(posedge clk) begin
    if (!active) begin
        state <= IDLE;
        addr <= 0;
        rd_pending <= 0;
        rd_armed <= 0;
        rd_valid <= 0;
        bit_index <= 0;
        cell_ticks <= 0;
        current_track <= 0;
        current_side <= 0;
        seek <= 1;
        shift <= 0;
        valid <= 0;
        data <= 0;
        mark <= 0;
        crc_zero <= 0;
        mfm_shift <= 0;
        mfm_phase <= 0;
        mfm_aligned <= 0;
        last_mark <= 0;
        mfm_crc <= 16'hffff;
        next_valid <= 0;
        fetch_next <= 0;
    end else if (cep) begin
        valid <= 0;
        if (rd_pending) begin
            if (!slot_busy) rd_armed <= 1;
            if (rd_armed && rd_ack) begin
                rd_byte <= rd_data;
                rd_valid <= 1;
                rd_pending <= 0;
            end
        end

        if (track != current_track || side != current_side) begin
            current_track <= track;
            current_side <= side;
            shift <= 0;
            mfm_shift <= 0;
            mfm_phase <= 0;
            mfm_aligned <= 0;
            last_mark <= 0;
            mfm_crc <= 16'hffff;
            seek <= 1;
        end else if (seek && !rd_pending) begin
            // Retire the previous track's fetch before reusing the port.
            seek <= 0;
            next_valid <= 0;
            fetch_next <= 0;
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
                        state <= FIRST_BYTE;
                    end
                end
                FIRST_BYTE: if (rd_valid) begin
                    current_byte <= rd_byte;
                    issue(track_base + {5'd0, next_index});
                    cell_ticks <= 0;
                    state <= PLAY;
                end else if (!rd_pending)
                    issue(track_base + {5'd0, bit_index[19:3]});
                PLAY: begin
                    if (rd_valid) begin
                        next_byte <= rd_byte;
                        next_valid <= 1;
                        rd_valid <= 0;
                    end
                    if (fetch_next) begin
                        issue(track_base + {5'd0, next_index});
                        fetch_next <= 0;
                    end
                    if (spinning) begin
                        if (cell_ticks != timing - 8'd1)
                            cell_ticks <= cell_ticks + 8'd1;
                        else if (!at_boundary || next_valid) begin
                            if (hd_mfm) begin
                                mfm_shift <= mfm_word[14:0];
                                mfm_phase <= mfm_phase + 1'b1;
                                if (mfm_sync || mfm_byte) begin
                                    data <= mfm_data;
                                    valid <= 1;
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
                                current_byte <= next_byte;
                                next_valid <= 0;
                                fetch_next <= 1;
                            end
                        end
                    end
                end
                default: ; // idle, unmapped or a track without a usable bitstream
            endcase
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
    output            hd_mfm
);
reg [3:0] magic;
reg [7:0] disk_type;
always @(posedge clk) begin
    if (clear) begin
        magic <= 0;
        disk_type <= 0;
    end
    if (write_word) begin
        case (word_addr)
            8'd0: magic[0] <= word_data == 16'h4f4d;
            8'd1: magic[1] <= word_data == 16'h464f;
            8'd2: magic[2] <= word_data == 16'h0aff;
            8'd3: magic[3] <= word_data == 16'h0a0d;
            8'd10: disk_type <= word_data[15:8];
            default: ;
        endcase
    end
end
assign signature = &magic;
assign hd_mfm = disk_type == 8'd3;
assign double_sided = disk_type == 8'd2 || hd_mfm;
assign valid = signature && (disk_type == 8'd1 || double_sided) &&
               file_size >= 64'd1536 && file_size <= 64'd4194304;
endmodule
