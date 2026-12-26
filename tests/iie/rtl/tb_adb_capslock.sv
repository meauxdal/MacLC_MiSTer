module tb_adb_capslock;
    reg clk = 0, reset = 1;
    reg [10:0] ps2_key = 0;
    wire capslock;
    always #5 clk = ~clk;

    adb_device dut (
        .clk(clk), .reset(reset), .host_line(1'b1), .dev_line(),
        .ps2_key(ps2_key), .ps2_mouse(25'd0), .osd_chord(3'd0),
        .capslock(capslock)
    );

    task automatic send(input [9:0] event_data, input locked,
                        input [2:0] count, input [7:0] last);
        begin
            ps2_key = {~ps2_key[10], event_data};
            repeat (8) @(negedge clk);
            if (capslock !== locked || dut.kbdFifoWr !== count ||
                dut.kbdFifo[count-1] !== last)
                $fatal(1, "PS/2 %h: lock=%b count=%d expected %b/%d last=%h",
                       event_data, capslock, dut.kbdFifoWr, locked, count, last);
        end
    endtask

    initial begin
        repeat (2) @(negedge clk);
        reset = 0;
        send(10'h258, 1, 1, 8'h39);
        send(10'h058, 1, 1, 8'h39);
        send(10'h21c, 1, 2, 8'h00); // A
        send(10'h01c, 1, 3, 8'h80);
        send(10'h258, 0, 4, 8'hb9);
        send(10'h258, 0, 4, 8'hb9); // repeat
        send(10'h058, 0, 4, 8'hb9);
        send(10'h212, 0, 5, 8'h38); // Shift
        send(10'h012, 0, 6, 8'hb8);
        send(10'h258, 1, 7, 8'h39);
        reset = 1;
        repeat (2) @(negedge clk);
        reset = 0;
        send(10'h258, 1, 1, 8'h39);
        $display("PASS ADB Caps Lock");
        $finish;
    end
endmodule
