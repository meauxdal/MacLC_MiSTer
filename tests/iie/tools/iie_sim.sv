module iie_sim (
    input wire clk, por_n, cold_reset, mount, readonly,
    input wire req_valid, input wire [5:0] req_offset, input wire [15:0] req_wdata,
    output wire req_ready, rsp_valid, rsp_error, fault, boundary,
    output wire mem_valid, mem_write, mem_rsp_ready,
    output wire [16:0] mem_addr, output wire [15:0] mem_wdata,
    input wire mem_rsp_valid, input wire [15:0] mem_rdata,
    output wire capture_valid, output wire [7:0] capture_status,
    output wire [15:0] capture_address, cpu_address, instruction_address,
    output wire [63:0] lba, output wire [1:0] rd, wr,
    output wire [11:0] count, output wire [31:0] disk_out,
    input wire ack, strobe, input wire [12:0] index, input wire [15:0] disk_in,
    output wire mounted, complete, sync, writing, motor, q7, key_pending,
    output wire [8:0] qtrack,
    output wire [7:0] data, a, x, y, s, p, switches
);
    wire [22:0] iwm_control;
    wire [11:0] iwm_drive;
    wire req_word = 0, req_write = 1;
    wire [15:0] rsp_rdata;
    wire [7:0] capture_data;
    card_irq_candidate #(.IWM_BACKEND(1'b1)) dut (
        .clk(clk), .por_n(por_n), .runtime_mode(1'b1),
        .req_valid(req_valid), .req_ready(req_ready), .req_offset(req_offset),
        .req_word(req_word), .req_write(req_write), .req_wdata(req_wdata),
        .rsp_valid(rsp_valid), .rsp_ready(1'b1), .rsp_rdata(rsp_rdata), .rsp_error(rsp_error),
        .mem_valid(mem_valid), .mem_ready(!mem_rsp_valid), .mem_write(mem_write),
        .mem_addr(mem_addr), .mem_wdata(mem_wdata), .mem_rsp_valid(mem_rsp_valid),
        .mem_rsp_ready(mem_rsp_ready), .mem_rdata(mem_rdata), .fault(fault), .boundary(boundary),
        .cpu_address(cpu_address), .instruction_address(instruction_address),
        .capture_valid(capture_valid), .capture_status(capture_status),
        .capture_address(capture_address), .capture_data(capture_data),
        .capture_count(), .cpu_completed(), .debug_state(), .debug_trace(),
        .iwm_control(iwm_control), .iwm_drive(iwm_drive)
    );

    card_iwm_backend #(.DRIVE2(0)) drive (
        .clk(clk), .cold_reset(cold_reset), .control(iwm_control), .drive(iwm_drive),
        .write_protect(1'b0), .active(), .debug(), .scan_debug(),
        .sd_lba(lba), .sd_rd(rd), .sd_wr(wr), .sd_blk_cnt(count),
        .sd_ack({1'b0, ack}), .sd_buff_addr(index), .sd_buff_dout(disk_in),
        .sd_buff_din(disk_out), .sd_buff_wr(strobe),
        .img_mounted({1'b0, mount}), .img_readonly(readonly), .img_size(64'd234496)
    );

    assign mounted = drive.mounted;
    assign qtrack = drive.qtrack;
    assign motor = iwm_control[4];
    assign q7 = iwm_control[7];
    assign complete = dut.cpu_ready;
    assign sync = dut.cpu_sync;
    assign writing = dut.cpu_write;
    assign data = writing ? dut.cpu_wdata : dut.cpu_rdata;
    assign key_pending = dut.keyboard[7];
    assign switches = dut.display_switches;
    assign a = dut.processor.cpu.reg_a;
    assign x = dut.processor.cpu.reg_x;
    assign y = dut.processor.cpu.reg_y;
    assign s = dut.processor.cpu.reg_s;
    assign p = dut.processor.cpu.reg_p;
endmodule
