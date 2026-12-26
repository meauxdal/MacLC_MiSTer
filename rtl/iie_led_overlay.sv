module iie_led_overlay #(
    parameter integer HOLD_CYCLES = 1625000  // 50 ms at 32.5 MHz
) (
    input wire clk_sys, clk_vid, reset_sys,
    input wire enable, capslock,
    input wire [1:0] motor, activity,
    input wire ce_pixel, de, vblank, iie_mode,
    input wire [23:0] rgb_in,
    output reg [23:0] rgb_out
);
    localparam integer BITS = $clog2(HOLD_CYCLES + 1);
    wire [1:0] bright;
    genvar n;
    generate
    for (n = 0; n < 2; n = n + 1) begin : drives
        reg [BITS-1:0] hold_count = 0;
        always @(posedge clk_sys) begin
            if (reset_sys) hold_count <= 0;
            else if (activity[n]) hold_count <= HOLD_CYCLES[BITS-1:0];
            else if (hold_count != 0) hold_count <= hold_count - 1'b1;
        end
        assign bright[n] = hold_count != 0;
    end
    endgenerate

    reg [5:0] leds = 0;
    always @(posedge clk_sys)
        leds <= reset_sys ? 6'd0 : {enable, capslock, bright, motor};

    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [5:0] meta = 0, synced = 0;
    wire show, caps;
    wire [1:0] lit, busy;
    assign {show, caps, busy, lit} = synced;
    reg [9:0] x = 0;
    reg [8:0] y = 0;
    reg de_d = 0;
    always @(posedge clk_vid) begin
        meta <= leds;
        synced <= meta;
        if (ce_pixel) begin
            de_d <= de;
            x <= de ? x + 1'b1 : 10'd0;
            if (vblank) y <= 0;
            else if (de_d && !de) y <= y + 1'b1;
        end
    end

    // Apple ][ LEDs at (538,182), with each scanline doubled by the LC.
    always @* begin
        rgb_out = rgb_in;
        if (show && iie_mode && de && !vblank && {y[8:2], 2'b00} == 9'd364) begin
            case ({x[9:1], 1'b0})
                10'd538: if (lit[0]) rgb_out = busy[0] ? 24'hff1808 : 24'h500000;
                10'd542: if (lit[1]) rgb_out = busy[1] ? 24'hff1808 : 24'h500000;
                10'd546: if (caps) rgb_out = 24'hffb000;
                default: ;
            endcase
        end
    end
endmodule
