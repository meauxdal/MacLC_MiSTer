`timescale 1ns/1ps
// Polls the mouse over the ADB line and checks that every count and button
// change sent between and during polls reaches the replies.
module tb_adb_mouse;
    reg clk = 0, reset = 1, host_line = 1;
    reg [24:0] ps2_mouse = 0;
    reg [1:0] speed = 0;
    wire [24:0] scaled;
    se30_mouse_speed scaler (.clk(clk), .speed(speed), .ps2_in(ps2_mouse), .ps2_out(scaled));
    wire dev_line;
    always #15.625 clk = ~clk;

    adb_device dut (
        .clk(clk), .reset(reset), .host_line(host_line), .dev_line(dev_line),
        .ps2_key(11'd0), .ps2_mouse(scaled), .osd_chord(3'd0), .capslock()
    );

    integer sum_x = 0, sum_y = 0, want_x = 0, want_y = 0;
    integer presses = 0, releases = 0, i;
    reg down = 0, answered;
    reg [15:0] reply;

    task automatic packet(input signed [8:0] x, input signed [8:0] y, input b);
        begin
            ps2_mouse = {~ps2_mouse[24], y[7:0], x[7:0], 2'b00, y[8], x[8], 3'b0, b};
            want_x += x;
            want_y -= y;
            repeat (8) @(negedge clk);
        end
    endtask

    task automatic cell_out(input b);
        begin
            host_line = 0; repeat (b ? 340 : 600) @(negedge clk);
            host_line = 1; repeat (b ? 600 : 340) @(negedge clk);
        end
    endtask

    // Talk mouse register 0, decoding the reply from the low time of each cell.
    task automatic poll;
        integer n, low, quiet;
        reg [7:0] cmd;
        begin
            cmd = 8'h3C;
            host_line = 0; repeat (6700) @(negedge clk);
            host_line = 1; repeat (600) @(negedge clk);
            for (n = 7; n >= 0; n = n - 1) cell_out(cmd[n]);
            host_line = 0; repeat (600) @(negedge clk);
            host_line = 1;
            quiet = 0;
            while (dev_line && quiet < 3000) begin @(negedge clk); quiet = quiet + 1; end
            answered = !dev_line;
            if (answered) begin
                for (n = 0; n < 17; n = n + 1) begin
                    low = 0;
                    while (dev_line) @(negedge clk);
                    while (!dev_line) begin @(negedge clk); low = low + 1; end
                    if (n > 0) reply = {reply[14:0], low < 470};
                end
                sum_y += $signed(reply[14:8]);
                sum_x += $signed(reply[6:0]);
                if (!reply[15] && !down) presses = presses + 1;
                if (reply[15] && down) releases = releases + 1;
                down = !reply[15];
            end
            repeat (4000) @(negedge clk);
        end
    endtask

    task automatic drain;
        integer n;
        begin
            answered = 1;
            for (n = 0; n < 60 && answered; n = n + 1) poll;
            if (answered) $fatal(1, "mouse never went idle");
        end
    endtask

    task automatic check(input [8*24-1:0] name);
        begin
            if (sum_x != want_x || sum_y != want_y)
                $fatal(1, "%0s: got X=%0d Y=%0d, sent X=%0d Y=%0d", name, sum_x, sum_y, want_x, want_y);
        end
    endtask

    initial begin
        repeat (4) @(negedge clk);
        reset = 0;
        drain;
        for (i = 0; i < 3; i = i + 1) packet(5, 0, 0);
        packet(0, 3, 0);
        drain; check("packets between polls");
        packet(-160, 200, 0); packet(-256, 255, 0);
        drain; check("fast motion");
        packet(0, 0, 1); packet(0, 0, 0);
        drain;
        if (presses != 1 || releases != 1) $fatal(1, "click lost: %0d/%0d", presses, releases);
        for (i = 0; i < 5; i = i + 1) begin packet(0, 0, 1); packet(0, 0, 0); end
        packet(0, 0, 1);
        drain;
        if (!down) $fatal(1, "held button lost after a full queue");
        packet(0, 0, 0);
        drain;
        if (down) $fatal(1, "button stuck");
        // sweep packets across the whole poll, including the reply cycle
        fork
            for (i = 0; i < 12; i = i + 1) poll;
            repeat (1500) begin
                packet(1, -1, 0);
                repeat (197) @(negedge clk);
            end
        join
        drain; check("motion during polls");
        // one packet at each clock around the cycle that takes the report
        for (i = 0; i < 16; i = i + 1) begin
            packet(3, 2, 0);
            fork
                poll;
                begin
                    wait (dut.st == dut.S_TSTOP);
                    repeat (594 + i) @(negedge clk);
                    packet(7, -4, 0);
                end
            join
            drain; check("motion at the take");
        end
        for (i = 1; i <= 3; i = i + 1) begin
            speed = i[1:0];
            repeat (1 << i) packet(1, -3, 1);
            want_x += 1 - (1 << i);
            want_y += 3 - (3 << i);
            drain; check("fractional motion");
            if (!down) $fatal(1, "scaled press lost");
            packet(-16, 24, 0);
            want_x += 16 - (16 >> i);
            want_y += 24 - (24 >> i);
            drain; check("signed scaled motion");
            if (down) $fatal(1, "scaled release lost");
        end
        speed = 0;
        for (i = 0; i < 20; i = i + 1) packet(255, 0, 0);
        drain;
        if (sum_x - (want_x - 5100) != 2047) $fatal(1, "queue did not saturate");
        $display("PASS ADB mouse: X=%0d Y=%0d", sum_x, sum_y);
        $finish;
    end
endmodule
