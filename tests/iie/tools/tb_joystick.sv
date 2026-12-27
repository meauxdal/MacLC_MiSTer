`timescale 1ns/1ps
module tb_joystick;
    reg clk = 0, locked = 0, ready = 0;
    reg [15:0] axes = 0, addr = 0;
    reg two_drives = 0;
    reg [5:0] joy = 0;
    reg [1:0] keys = 0;
    always #5 clk = !clk;
    maclc_iie_binding dut (
        .clk_sys(clk), .clk_mem(clk), .pll_locked(locked), .memory_ready(1'b1),
        .host_reset(1'b0), .runtime_mode(1'b1), .pds_as_n(1'b1),
        .two_drives(two_drives), .joystick(joy), .joystick_analog(axes)
    );
    `define CARD dut.platform.card.card

    task tick(input integer count);
        repeat (count) @(negedge clk);
    endtask

    task check_port(input [15:0] port, input bit high);
        begin
            addr = port;
            #1;
            if (`CARD.cpu_rdata !== {high, 7'b0})
                $fatal(1, "%h got %h expected D7=%b", port, `CARD.cpu_rdata, high);
        end
    endtask

    initial begin
        force `CARD.cpu_address = addr;
        force `CARD.cpu_ready = ready;
        force `CARD.apple_keys = keys;
        tick(2);
        locked = 1;
        tick(4);
        check_port('hC020, 0);
        if (`CARD.allowed_io !== 1) $fatal(1, "Cassette output rejected");
        check_port('hC040, 0);
        if (`CARD.allowed_io !== 1) $fatal(1, "Game strobe rejected");
        check_port('hC04F, 0);
        if (`CARD.allowed_io !== 1) $fatal(1, "Game strobe mirror rejected");
        check_port('hC064, 0);
        ready = 1;
        addr = 'hC070;
        tick(1);
        addr = 'hC064;
        tick(1407);
        check_port('hC064, 1);
        check_port('hC065, 1);
        tick(1);
        check_port('hC064, 0);
        check_port('hC065, 0);

        axes = 'h7F80;
        addr = 'hC077;
        tick(1);
        axes = 0;
        check_port('hC06C, 0);
        tick(2804);
        check_port('hC06D, 1);
        tick(1);
        check_port('hC065, 0);

        joy = 6'b001001;
        addr = 'hC070;
        tick(1);
        check_port('hC064, 1);
        check_port('hC065, 0);
        joy = 6'b000110;
        addr = 'hC071;
        tick(1);
        check_port('hC064, 0);
        check_port('hC065, 1);
        tick(1408);
        check_port('hC066, 0);
        check_port('hC067, 0);
        check_port('hC065, 1);

        joy = 6'b001111;
        addr = 'hC070;
        tick(1);
        check_port('hC064, 1);
        check_port('hC065, 1);
        tick(1408);
        check_port('hC064, 0);
        check_port('hC065, 0);

        joy = 6'b010001;
        axes = 'h40C0;
        addr = 'hC070;
        tick(1);
        addr = 'hC064;
        ready = 0;
        tick(5);
        ready = 1;
        tick(703);
        check_port('hC064, 1);
        tick(1);
        check_port('hC064, 0);
        check_port('hC065, 1);
        check_port('hC061, 1);
        check_port('hC062, 0);
        keys = 2;
        check_port('hC06A, 1);
        joy = 6'b100000;
        keys = 1;
        check_port('hC069, 1);
        check_port('hC062, 1);
        check_port('hC063, 0);
        keys = 0;
        check_port('hC061, 0);
        two_drives = 1;
        joy = 6'b111001;
        axes = 'h807F;
        check_port('hC061, 0);
        check_port('hC062, 0);
        keys = 3;
        check_port('hC061, 1);
        check_port('hC062, 1);
        addr = 'hC070;
        tick(1);
        addr = 'hC064;
        tick(1407);
        check_port('hC064, 1);
        check_port('hC065, 1);
        tick(1);
        check_port('hC064, 0);
        check_port('hC065, 0);
        $display("PASS IIe joystick");
        $finish;
    end
endmodule
