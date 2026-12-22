`timescale 1ns/1ps
// Angular position across track loads in flux_drive: lengths change while
// spinning, with the provisional bit counts the WOZ controller presents.
module tb_flux_rescale;
    reg clk = 0, ce = 0, reset = 1, motor = 1, done = 0;
    reg [31:0] bits = 0;
    integer failures = 0;
    always #15 clk = !clk;
    always @(negedge clk) ce <= !ce;

    flux_drive dut (
        .IS_35_INCH(1'b0), .DRIVE_ID(2'd0), .CLK_14M(clk), .CE_14M(ce), .RESET(reset),
        .PHASES(4'b0), .IMMEDIATE_PHASES(4'b0), .LATCHED_SENSE_REG(3'b0), .IWM_MODE(5'b0),
        .MOTOR_ON(motor), .SW_MOTOR_ON(motor), .DISKREG_SEL(1'b0), .SEL35(1'b0),
        .DRIVE_SELECT(1'b0), .DRIVE_SLOT(1'b0), .DISK_MOUNTED(1'b1), .DISK_WP(1'b1),
        .DOUBLE_SIDED(1'b0), .TRACK_BIT_COUNT(bits), .TRACK_LOADED(1'b1),
        .TRACK_LOAD_COMPLETE(done), .BRAM_DATA(8'h96), .OPTIMAL_BIT_TIMING(8'd32),
        .IS_FLUX_TRACK(1'b0), .FLUX_DATA_SIZE(32'd0), .FLUX_TOTAL_TICKS(32'd0),
        .SD_TRACK_ACK(1'b0), .WRITE_BIT(1'b0), .WRITE_STROBE(1'b0), .WRITE_MODE(1'b0),
        .CHUNK_LOADED(2'd0), .CHUNK_LOADING(1'b0)
    );

    task ticks(input integer n);
        repeat (n) begin @(posedge clk); while (!ce) @(posedge clk); end
    endtask

    task set_bits(input [31:0] value);
        begin @(negedge clk) bits = value; ticks(2); end
    endtask

    // Finish a load as `final_bits` and compare the position with the angle.
    task finish(input [31:0] final_bits, input integer old_bits, input [8*24-1:0] name);
        integer was, now, expected;
        begin
            ticks(100);
            @(negedge clk);
            while (ce) @(negedge clk);
            #1 was = dut.bit_position;
            bits = final_bits;
            done = 1;
            @(posedge clk);
            while (!ce) @(posedge clk);
            #1 now = dut.bit_position;
            @(negedge clk) done = 0;
            expected = (longint'(was) * final_bits) / old_bits;
            if (now - expected > 8 || expected - now > 8) begin
                $display("FAIL %0s: %0d of %0d became %0d of %0d, expected %0d",
                         name, was, old_bits, now, final_bits, expected);
                failures = failures + 1;
            end else $display("ok   %0s: %0d -> %0d", name, was, now);
            ticks(10);
        end
    endtask

    task place(input [16:0] position);
        begin @(negedge clk) dut.bit_position = position; ticks(2); end
    endtask

    initial begin
        ticks(10);
        reset = 0;
        // First load with the motor stopped sets the length reference.
        motor = 0;
        ticks(10);
        set_bits(51000);
        @(negedge clk) done = 1;
        ticks(2);
        @(negedge clk) done = 0;
        motor = 1;
        ticks(2000);

        place(40000); set_bits(50000); finish(50000, 51000, "shorter track");
        place(30000); set_bits(52345); finish(52345, 50000, "longer track");
        // A blank half track zeroes the count; the next one arrives bytewise.
        place(30000); set_bits(0); set_bits(52345 & 255); set_bits(52345);
        finish(52345, 52345, "same length, bytewise");
        place(30000); set_bits(0); set_bits(50000 & 255); set_bits(50000);
        finish(50000, 52345, "new length, bytewise");
        // WOZ1 shows 51200 until the real count lands with the load.
        place(30000); set_bits(51200); finish(50000, 50000, "WOZ1 same length");
        if (failures != 0) $fatal(1, "%0d failures", failures);
        $display("PASS flux rescale");
        $finish;
    end
endmodule
