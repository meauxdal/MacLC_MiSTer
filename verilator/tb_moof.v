`timescale 1ns/1ps
// From the Mac LC root:
// iverilog -g2012 -s tb_moof -o /tmp/tb_moof rtl/floppy_moof.v verilator/tb_moof.v
// vvp /tmp/tb_moof
module tb_moof;
reg clk = 0;
always #5 clk = ~clk;
reg active = 0, spinning = 0, side = 0;
reg [6:0] track = 0;
reg [22:0] image_bytes = 23'd2560;
wire [21:0] addr;
wire [7:0] data;
wire valid;

reg [3:0] cycle = 0;
always @(posedge clk) cycle <= cycle + 1'b1;
wire slot_busy = cycle == 1 || cycle == 2;
wire rd_ack = cycle == 2;
reg [21:0] slot_addr;
always @(posedge clk) if (cycle == 1) slot_addr <= addr;

function [7:0] image_byte(input [21:0] a);
    reg [39:0] bits;
    begin
        bits = {8'hff, 2'b00, 8'hd5, 8'haa, 8'h96, 6'd0};
        case (a)
            24: image_byte = 8'd16;
            88: image_byte = 0;
            89: image_byte = 1;
            90: image_byte = 2;
            256: image_byte = 3;
            260: image_byte = 34;
            264: image_byte = 4;
            268: image_byte = 24;
            273: image_byte = 32; // 8192 blocks would alias offset zero
            276: image_byte = 24;
            1536,1537,1538,1539,1540: image_byte = bits >> ((1540-a)*8);
            2048: image_byte = 8'hd5;
            2049: image_byte = 8'haa;
            2050: image_byte = 8'had;
            default: image_byte = (a >= 88 && a < 248) ? 8'hff : 0;
        endcase
    end
endfunction
floppy_moof player (
    .clk(clk), .cep(1'b1), .active(active), .spinning(spinning),
    .track(track), .side(side), .image_bytes(image_bytes), .hd_mfm(1'b0), .addr(addr),
    .slot_busy(slot_busy), .rd_ack(rd_ack), .rd_data(image_byte(slot_addr)),
    .unlocked(1'b0), .gcr_wr(1'b0), .gcr_stb(1'b0), .gcr_byte(8'd0),
    .mfm_wr(1'b0), .mfm_stb(1'b0), .mfm_wdata(8'd0), .mfm_wmark(1'b0), .wr_ack(1'b0),
    .data(data), .valid(valid)
);

reg clear = 0, write_word = 0;
reg [7:0] word_addr = 0;
reg [15:0] word_data = 0;
reg [63:0] file_size = 2560;
wire signature, header_valid, double_sided, hd_mfm;
moof_header header (
    .clk(clk), .clear(clear), .write_word(write_word), .word_addr(word_addr),
    .word_data(word_data), .file_size(file_size), .signature(signature),
    .valid(header_valid), .double_sided(double_sided), .hd_mfm(hd_mfm)
);

task header_word(input [7:0] a, input [15:0] d);
    begin
        word_addr = a;
        word_data = d;
        write_word = 1;
        @(negedge clk);
        write_word = 0;
    end
endtask

integer previous;
task expect_byte(input [7:0] wanted, input integer distance);
    begin
        do @(negedge clk); while (!valid);
        if (data !== wanted) $fatal(1,"got %02x, want %02x at %0t",data,wanted,$time);
        if (distance != 0 && $time - previous != distance * 10)
            $fatal(1,"unexpected cell timing for %02x at %0t",data,$time);
        previous = $time;
    end
endtask

task expect_blank;
    begin
        repeat (24) @(negedge clk); // Let any read from the previous track finish.
        repeat (1500) begin
            @(negedge clk);
            if (valid || addr >= 1536) $fatal(1,"invalid track reached image data");
        end
    end
endtask

initial begin
    repeat (6) @(negedge clk);
    clear = 1;
    header_word(0,16'h4f4d); clear = 0;
    header_word(1,16'h464f); header_word(2,16'h0aff); header_word(3,16'h0a0d);
    header_word(10,16'h0201);
    if ({signature,header_valid,double_sided} !== 3'b111) $fatal(1,"GCR header rejected");
    file_size = 4194305; #1;
    if (header_valid) $fatal(1,"oversized header accepted");
    file_size = 2560;
    header_word(10,16'h0301);
    if (!header_valid || !hd_mfm || !double_sided) $fatal(1,"HD MFM header rejected");

    active = 1;
    repeat (500) begin
        @(negedge clk);
        if (valid) $fatal(1,"motor is stopped");
    end
    spinning = 1;
    expect_byte(8'hff,0);
    expect_byte(8'hd5,160); // FF is followed by two extra zero cells
    expect_byte(8'haa,128);
    expect_byte(8'h96,128);
    expect_byte(8'hff,128); // exactly 34 bits, no byte padding on wrap

    active = 0;
    @(negedge clk);
    side = 1; active = 1;
    expect_byte(8'hd5,0);
    expect_byte(8'haa,128);
    expect_byte(8'had,128);

    // Seek while the current track can still have an SDRAM fetch in flight.
    track = 1; side = 0;
    expect_blank();
    track = 2; // unmapped
    expect_blank();
    active = 0;
    @(negedge clk);
    track = 0; side = 1; image_bytes = 23'd2050; active = 1;
    expect_blank(); // last bitstream byte is outside EOF
    $display("PASS MOOF GCR framing, sync timing, track wrap and bounds");
    $finish;
end
initial begin
    #150000;
    $fatal(1,"timeout");
end
endmodule
`timescale 1ns/1ps
module tb_moof_mfm;
reg clk=0;
always #5 clk=~clk;
reg active=0;
wire [21:0] addr;
wire [7:0] data;
wire valid, mark, index, crc_zero;
reg [3:0] slot=0;
always @(posedge clk) slot <= slot+1'b1;
reg [21:0] slot_addr;
always @(posedge clk) if (slot==1) slot_addr<=addr;
reg [159:0] stream;
reg [7:0] rd_data;
localparam [21:0] BASE=22'd2103808; // 4109 blocks, above the old 2 MiB limit

// Missing-clock A1 marks followed by a valid MFM ID field and CRC.
function [15:0] encode(input [7:0] value,input previous);
    reg [15:0] bits;
    begin
        for (integer i=7;i>=0;i=i-1) begin
            bits[2*i+1]=!(previous || value[i]);
            bits[2*i]=value[i];
            previous=value[i];
        end
        encode=bits;
    end
endfunction
function [15:0] crc16(input [15:0] seed,input [7:0] value);
    reg [15:0] crc;
    begin
        crc=seed ^ {value,8'd0};
        repeat (8) crc=(crc[15] ? 16'h1021 : 16'h0000) ^ (crc<<1);
        crc16=crc;
    end
endfunction
localparam [15:0] CHECK = crc16(crc16(crc16(crc16(crc16(16'hcdb4,8'hfe),8'h03),8'h01),8'h07),8'h02);
initial stream={16'h4489,16'h4489,16'h4489,encode(8'hfe,1),encode(8'h03,0),encode(8'h01,1),
                encode(8'h07,1),encode(8'h02,1),encode(CHECK[15:8],0),encode(CHECK[7:0],CHECK[8])};

always @* begin
    case (slot_addr)
        24: rd_data=8;
        88: rd_data=0;
        256: rd_data=13; 257: rd_data=16;
        260: rd_data=160;
        default: rd_data=slot_addr>=BASE && slot_addr<BASE+20 ?
                         stream >> ((BASE+19-slot_addr)*8) : 0;
    endcase
end
floppy_moof player (
    .clk(clk),.cep(1'b1),.active(active),.spinning(1'b1),
    .track(7'd0),.side(1'b0),.image_bytes(BASE+23'd20),.hd_mfm(1'b1),
    .addr(addr),.slot_busy(slot==1 || slot==2),.rd_ack(slot==2),.rd_data(rd_data),
    .unlocked(1'b0), .gcr_wr(1'b0), .gcr_stb(1'b0), .gcr_byte(8'd0),
    .mfm_wr(1'b0), .mfm_stb(1'b0), .mfm_wdata(8'd0), .mfm_wmark(1'b0), .wr_ack(1'b0),
    .data(data),.valid(valid),.mark(mark),.crc_zero(crc_zero),.index(index)
);
integer previous;
task expect_byte(input [7:0] wanted,input wanted_mark,input wanted_crc,input integer check_timing);
    begin
        do @(negedge clk); while(!valid);
        if ({data,mark,crc_zero} !== {wanted,wanted_mark,wanted_crc})
            $fatal(1,"got %h %b %b expected %h %b %b",data,mark,crc_zero,wanted,wanted_mark,wanted_crc);
        if (check_timing && $time-previous!=1280) $fatal(1,"HD cadence at %0t",$time);
        previous=$time;
    end
endtask
initial begin
    repeat(4) @(negedge clk);
    active=1;
    expect_byte(8'ha1,1,0,0);
    if (!index) $fatal(1,"missing index on first track");
    expect_byte(8'ha1,1,0,1); expect_byte(8'ha1,1,0,1); expect_byte(8'hfe,0,0,1);
    expect_byte(8'h03,0,0,1); expect_byte(8'h01,0,0,1);
    expect_byte(8'h07,0,0,1); expect_byte(8'h02,0,0,1);
    expect_byte(CHECK[15:8],0,0,1); expect_byte(CHECK[7:0],0,1,1);
    expect_byte(8'ha1,1,0,1);
    $display("PASS HD MFM image above 2 MiB, marks, CRC, wrap and cadence");
    $finish;
end
initial begin #100000; $fatal(1,"timeout"); end
endmodule
