module tb_iie_led_overlay;
    reg clk_sys = 0, clk_vid = 0, reset_sys = 1;
    always #3 clk_sys = ~clk_sys;
    always #5 clk_vid = ~clk_vid;
    reg enable = 1, capslock = 1, iie_mode = 1;
    reg ce_pixel = 1, de = 0, vblank = 1;
    reg [1:0] motor = 3, activity = 2;
    reg [23:0] rgb_in = 24'h123456;
    wire [23:0] rgb_out;
    iie_led_overlay #(.HOLD_CYCLES(32)) dut (.*);

    task automatic raster(input [23:0] d1, d2, caps);
        integer x, y;
        reg [23:0] expected;
        begin
            vblank = 1;
            repeat (6) @(negedge clk_vid);
            vblank = 0;
            for (y = 0; y < 384; y = y + 1) begin
                for (x = 0; x <= 560; x = x + 1) begin
                    de = x < 560;
                    expected = rgb_in;
                    if (y >= 364 && y < 368) begin
                        if (x == 538 || x == 539) expected = d1;
                        if (x == 542 || x == 543) expected = d2;
                        if (x == 546 || x == 547) expected = caps;
                    end
                    @(posedge clk_vid);
                    if (rgb_out !== expected)
                        $fatal(1, "(%d,%d) got %h expected %h", x, y, rgb_out, expected);
                    @(negedge clk_vid);
                end
            end
        end
    endtask

    initial begin
        repeat (4) @(negedge clk_sys);
        reset_sys = 0;
        raster(24'h500000, 24'hff1808, 24'hffb000);
        @(negedge clk_sys);
        activity = 1;
        @(negedge clk_sys);
        activity = 0;
        repeat (31) @(negedge clk_sys);
        if (dut.bright !== 1) $fatal(1, "drive 1 hold");
        @(negedge clk_sys);
        if (dut.bright !== 0) $fatal(1, "hold expiry");
        capslock = 0;
        motor = 1;
        activity = 3;
        raster(24'hff1808, rgb_in, rgb_in);
        capslock = 1;
        iie_mode = 0;
        raster(rgb_in, rgb_in, rgb_in);
        iie_mode = 1;
        enable = 0;
        raster(rgb_in, rgb_in, rgb_in);
        $display("PASS IIe LED overlay");
        $finish;
    end
endmodule
