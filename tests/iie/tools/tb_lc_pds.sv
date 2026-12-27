`timescale 1ns/1ps
module tb_lc_pds;
    reg clk = 0, locked = 0, as_n = 1, rw = 1;
    reg [31:0] address = 0;
    wire claim, dtack_n;
    wire [15:0] data;
    always #5 clk = !clk;
    maclc_iie_binding dut (
        .clk_sys(clk), .clk_mem(clk), .pll_locked(locked), .memory_ready(1'b1),
        .host_reset(1'b0), .runtime_mode(1'b0), .pds_as_n(as_n), .pds_fc(3'd5),
        .pds_address(address), .pds_rw(rw), .pds_write_data(16'h1234),
        .pds_uds_n(as_n), .pds_lds_n(as_n), .pds_read_data(data),
        .claim(claim), .dtack_n(dtack_n), .native_ack(1'b0), .floppy_req(1'b0),
        .two_drives(1'b0), .joystick(6'b0), .joystick_analog(16'b0)
    );

    task cycle(input [31:0] addr, input bit reading, input [15:0] expected);
        begin
            address = addr;
            rw = reading;
            as_n = 0;
            @(negedge clk);
            if (claim !== 1) $fatal(1, "No claim for %h", addr);
            wait (dtack_n === 0);
            @(negedge clk);
            if (reading && data !== expected) $fatal(1, "%h returned %h", addr, data);
            as_n = 1;
            repeat (2) @(negedge clk);
            if (claim !== 0 || dtack_n !== 1) $fatal(1, "Cycle held");
        end
    endtask

    initial begin
        #5000 $fatal(1, "PDS timeout at %h", address);
    end
    initial begin
        repeat (3) @(negedge clk);
        locked = 1;
        repeat (8) @(negedge clk);
        cycle(32'hFE00001C, 0, 0);
        cycle(32'hFE000000, 1, 16'hFFFF);
        cycle(32'h00E0001C, 1, 16'h1234);
        cycle(32'hFEE0001C, 1, 16'h1234);
        $display("PASS LC PDS aliases and open bus");
        $finish;
    end
endmodule
