// Declaration ROM for the Apple IIe Card in slot $E, for the LC II.
//
// The LC and LC II ROMs find the card by probing it and list it in slot 0.
// IIe Startup accepts slot 0 only on an LC, so elsewhere the card has to be
// found in its own slot. The contents are a stand-in written by
// scripts/gen_iie_declrom.py: no dump of a real card's ROM is known.
//
// data follows address by one clock. Everything outside the last 256 bytes
// of the slot reads as empty.
module iie_declrom (
    input  wire        clk,
    input  wire [31:0] address,
    output wire [15:0] data
);
    reg [15:0] rom [0:127];
    initial begin
`ifdef VERILATOR
        $readmemh("../rtl/iie_declrom.hex", rom);
`else
        $readmemh("rtl/iie_declrom.hex", rom);
`endif
    end

    reg        hit = 0;
    reg [15:0] rom_q = 16'hFFFF;
    always @(posedge clk) begin
        hit   <= address[31:8] == 24'hFEFFFF;
        rom_q <= rom[address[7:1]];
    end
    assign data = hit ? rom_q : 16'hFFFF;
endmodule
