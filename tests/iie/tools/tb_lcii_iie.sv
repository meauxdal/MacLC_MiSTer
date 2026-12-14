`timescale 1ns/1ps
module tb_lcii_iie;
    reg clk = 0, memory_ready = 0, host_reset = 1;
    always #5 clk = !clk;
    reg [31:0] cpu_addr = 0, cpu_dout = 0;
    reg [2:0] cpu_fc = 5;
    reg [1:0] cpu_siz = 1;
    reg cpu_as_n = 1, cpu_ds_n = 1, cpu_rw_n = 1;
    wire claim, dtack_n, error, vr_req, vr_we;
    wire [15:0] read_data;
    wire [22:0] vr_addr;
    wire [3:0] vr_be;
    wire [31:0] vr_wdata;
    reg [31:0] vr_rdata = 32'h11223344;
    reg vr_ack = 0;
    lcii_iie_binding dut (.*);

    always @(posedge clk) begin
        vr_ack <= vr_req;
        if (vr_req && !vr_ack) begin
            if (vr_addr !== 23'h580000) $fatal(1, "bad SDRAM address");
            case (vr_be)
                4'b1100: if (vr_we) vr_rdata[31:16] <= vr_wdata[31:16];
                4'b0011: if (vr_we) vr_rdata[15:0] <= vr_wdata[15:0];
                default: $fatal(1, "bad byte enables");
            endcase
        end
    end

    task access_bus(input [31:0] addr, input [1:0] size, input reading, input [15:0] data);
        begin
            @(negedge clk);
            cpu_addr = addr;
            cpu_siz = size;
            cpu_rw_n = reading;
            cpu_dout = {data, 16'hdead};
            cpu_as_n = 0;
            @(negedge clk);
            if (!claim || !dtack_n) $fatal(1, "bad address phase %h", addr);
            cpu_ds_n = 0;
            do @(negedge clk); while (dtack_n && !error);
            if (error || !claim || (reading && read_data !== data))
                $fatal(1, "access %h expected %h got %h", addr, data, read_data);
            cpu_as_n = 1;
            cpu_ds_n = 1;
        end
    endtask

    initial begin
        repeat (4) @(negedge clk);
        memory_ready = 1;
        repeat (5) @(negedge clk);
        host_reset = 0;
        repeat (3) @(negedge clk);
        access_bus(32'hFE000021, 1, 0, 16'h7BA5);
        access_bus(32'h00E00021, 1, 1, 16'hFFA5);
        access_bus(32'h80E0001C, 2, 0, 16'h0000);
        access_bus(32'hFEE00010, 1, 0, 16'h5A00);
        access_bus(32'hFE00001C, 2, 0, 16'h0002);
        access_bus(32'hFE000010, 1, 0, 16'hB600);
        if (vr_rdata !== 32'h115A33B6) $fatal(1, "partial write %h", vr_rdata);
        access_bus(32'hFE00001C, 2, 0, 16'h0002);
        access_bus(32'hFE000010, 1, 1, 16'hB6FF);
        access_bus(32'hFE00001C, 2, 1, 16'h0003);
        $display("PASS LC II PDS aliases, byte lanes, stream index and SDRAM halfwords");
        $finish;
    end
    initial #50000 $fatal(1, "timeout");
endmodule
