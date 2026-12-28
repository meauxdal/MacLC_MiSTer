`timescale 1ns/1ps
module tb_y_cable;
    reg clk = 0, cold_reset = 1, connected = 0;
    reg [22:0] control = 0;
    wire [11:0] drive;
    always #5 clk = ~clk;

    card_iwm_backend #(.SWITCHABLE_DRIVE2(1)) dut (
        .clk(clk), .cold_reset(cold_reset), .control(control), .drive(drive),
        .drive2_connected(connected), .write_protect(1'b0),
        .sd_ack(2'b0), .sd_buff_addr(13'b0), .sd_buff_dout(16'b0),
        .sd_buff_wr(1'b0), .img_mounted(2'b0), .img_readonly(1'b1), .img_size(64'b0)
    );

    task check_select(input bit second, input [1:0] expected);
        begin
            control[5] = second;
            #1;
            if ({dut.unit[1].disk.selected, dut.unit[0].disk.selected} !== expected)
                $fatal(1, "Drive select mismatch, connected=%b drive2=%b", connected, second);
            if (drive[7:0] !== (expected == 0 ? 8'h00 : 8'hA5))
                $fatal(1, "Unexpected read latch %h", drive);
        end
    endtask

    initial begin
        repeat (5) @(negedge clk);
        cold_reset = 0;
        control[4] = 1;
        force dut.sr = 8'hA5;
        check_select(0, 1);
        check_select(1, 0);
        if (drive[8] !== 1 || dut.flux !== 0 || dut.bit_timer !== 0)
            $fatal(1, "Absent drive sense or timing");
        connected = 1;
        check_select(0, 1);
        check_select(1, 2);
        repeat (2400) @(negedge clk);
        if (!dut.unit[1].disk.spinning || dut.unit[0].disk.spinning)
            $fatal(1, "Drive 2 did not spin independently");
        connected = 0;
        check_select(1, 0);
        repeat (2) @(negedge clk);
        if (dut.unit[1].disk.spinning) $fatal(1, "Disconnected motor");
        check_select(0, 1);
        $display("PASS IIe Y-cable drive selection");
        $finish;
    end
endmodule
