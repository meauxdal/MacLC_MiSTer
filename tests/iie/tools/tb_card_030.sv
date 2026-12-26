// The IIe card binding and its declaration ROM on the LC II's 68030.
//
// The bus is wired as in MacLC.sv. The program (check_card_030.py) runs the
// LC II ROM's own card probe, reads the declaration ROM and streams data
// through the card's memory window. PASS and FAIL are fetch addresses.
`timescale 1ns/1ps
module tb_card_030;
    reg clk_mem = 0, clk_sys = 0, clk_cpu = 0;
    always #7.692 begin
        clk_mem = ~clk_mem;
        if (clk_mem) begin
            clk_sys = ~clk_sys;
            if (clk_sys) clk_cpu = ~clk_cpu;
        end
    end

    reg reset = 1, memory_ready = 0, overlay = 1;
    wire [31:0] cpu_a;
    wire [31:0] a = {cpu_a[31:1], 1'b0};        // as MacLC.sv ties cpuAddr[0]
    wire [15:0] dout, card_data, slot_dout;
    wire [2:0] fc;
    wire as_n, uds_n, lds_n, rw, claim_raw, card_dtack_n, card_error;

    wire claim = claim_raw && !as_n && fc != 3'b111;
    wire slot_space = a[31:24] >= 8'hF1 && a[31:24] <= 8'hFE;
    wire fc7_berr = fc == 3'b111 && a[19:16] != 4'hF;
    wire low = a[31:24] == 0;
    wire rom = low && (a[23:20] == 4'hA || (overlay && rw && a[23:20] == 0));
    wire ram = low && !rom && a[23:22] == 0;
    wire mem = !as_n && (rom || ram) && !claim && fc != 3'b111;
    reg done = 0, seen = 0;
    reg [15:0] rdata = 0;
    wire dtack_n = fc7_berr ? 1'b1 :
                   claim ? (card_error ? 1'b1 : card_dtack_n) :
                   (slot_space && !as_n) ? 1'b0 :
                   mem ? !done : as_n;
    wire [15:0] din = claim ? card_data : slot_space ? slot_dout : mem ? rdata : 16'hFFFF;

    reg [15:0] rom_mem [0:262143], ram_mem [0:32767];
    always @(posedge clk_sys) begin
        seen <= mem;
        done <= mem && seen;
        if (mem && !seen) begin
            rdata <= rom ? rom_mem[a[18:1]] : ram_mem[a[15:1]];
            if (!rw && !uds_n) ram_mem[a[15:1]][15:8] <= dout[15:8];
            if (!rw && !lds_n) ram_mem[a[15:1]][7:0] <= dout[7:0];
        end
        if (!as_n && a[31:20] == 12'h00A) overlay <= 0;
    end

    wire phi2_due;
    mc68030_lcii cpu (
        .clk(clk_sys), .clk_cpu(clk_cpu), .reset(reset), .phi1(!phi2_due), .phi2(phi2_due), .phi2_due(phi2_due),
        .addr(cpu_a), .fc(fc), .as_n(as_n), .uds_n(uds_n), .lds_n(lds_n), .rw_n(rw), .longword(),
        .dout(dout), .din(din), .dtack_n(dtack_n), .berr(fc7_berr && !as_n),
        .cacheable(mem && !overlay), .ipl(3'b111), .reset_n(),
        .E_PosClkEn(), .E_NegClkEn(), .vma_n(), .vpa_n(1'b1), .busstate());

    iie_declrom declrom (.clk(clk_sys), .address(a), .data(slot_dout));

    // Card memory with a latency that varies, as SDRAM's does.
    wire native_req, native_we;
    wire [23:0] native_addr;
    wire [15:0] native_din;
    reg native_ack = 0;
    reg [15:0] native_dout = 0, card_mem [0:131071];
    reg [4:0] wait_ticks = 0, spread = 1;
    always @(posedge clk_mem) begin
        spread <= {spread[3:0], spread[4] ^ spread[2]};
        if (!native_req) begin
            native_ack <= 0;
            wait_ticks <= 4 + {1'b0, spread[3:0]};
        end else if (wait_ticks != 0) wait_ticks <= wait_ticks - 1'd1;
        else if (!native_ack) begin
            if (native_addr < 24'h540000 || native_addr >= 24'h560000) begin
                $display("FAIL: card memory address %h", native_addr);
                $finish;
            end
            native_ack <= 1;
            native_dout <= card_mem[17'(native_addr - 24'h540000)];
            if (native_we) card_mem[17'(native_addr - 24'h540000)] <= native_din;
        end
    end

    maclc_iie_binding #(.IWM_BACKEND(1'b1)) card (
        .two_drives(1'b0), .joystick(6'd0), .joystick_analog(16'd0),
        .clk_sys(clk_sys), .clk_mem(clk_mem), .pll_locked(1'b1), .memory_ready(memory_ready), .host_reset(reset),
        .pds_address(a), .pds_fc(fc), .pds_as_n(as_n), .pds_uds_n(uds_n), .pds_lds_n(lds_n), .pds_rw(rw), .pds_write_data(dout),
        .runtime_mode(1'b0), .debug_status(), .diagnostic_boundary(), .diagnostic_fault(),
        .claim(claim_raw), .dtack_n(card_dtack_n), .error(card_error), .pds_read_data(card_data),
        .floppy_req(1'b0), .floppy_addr(24'd0), .floppy_ack(), .floppy_data(),
        .native_req(native_req), .native_we(native_we), .native_addr(native_addr),
        .native_din(native_din), .native_ack(native_ack), .native_dout(native_dout),
        .iwm_control(iwm_control), .iwm_drive(iwm_drive));

    // Both 5.25 drives, empty.
    wire [22:0] iwm_control;
    wire [11:0] iwm_drive;
    card_iwm_backend #(.SWITCHABLE_DRIVE2(1'b1)) drives (
        .drive2_connected(1'b0), .clk(clk_sys), .cold_reset(!memory_ready),
        .control(iwm_control), .drive(iwm_drive), .write_protect(1'b0), .active(), .debug(), .scan_debug(),
        .sd_lba(), .sd_rd(), .sd_wr(), .sd_ack(2'b00), .sd_buff_addr(8'd0), .sd_blk_cnt(),
        .sd_buff_dout(16'd0), .sd_buff_din(), .sd_buff_wr(1'b0),
        .img_mounted(2'b00), .img_readonly(1'b0), .img_size(64'd0));

    integer clocks = 0, card_cycles = 0, slot_cycles = 0, high = 99, shortest_gap = 99, i;
    reg as_d = 1, writes_seen = 0;
    reg [15:0] id [0:127];
    string program_file;
    initial begin
        if (!$value$plusargs("PROGRAM=%s", program_file)) $fatal(1, "+PROGRAM needed");
        $readmemh(program_file, rom_mem);
        $readmemh("../rtl/iie_declrom.hex", id);
        for (i = 0; i < 32768; i = i + 1) ram_mem[i] = 0;
        repeat (8) @(posedge clk_sys);
        memory_ready = 1;
        repeat (32) @(posedge clk_sys);
        reset = 0;
    end
    always @(posedge clk_sys) if (!reset) begin
        clocks <= clocks + 1;
        as_d <= as_n;
        if (as_n) high <= high + 1;
        else begin
            if (as_d && high < shortest_gap) shortest_gap <= high;
            high <= 0;
        end
        if (as_d && !as_n && claim) card_cycles <= card_cycles + 1;
        if (as_d && !as_n && slot_space && !claim) slot_cycles <= slot_cycles + 1;
        if (iwm_control[7]) writes_seen <= 1;
        if (iwm_control[7] && (drives.unit[0].disk.write_mode && drives.unit[0].disk.selected)) begin
            $display("FAIL: the drive scan put a 5.25 drive in write mode");
            $finish;
        end
        if (card_error) begin
            $display("FAIL: card error at %h rw=%b", a, rw);
            $finish;
        end
        if (!as_n && fc == 3'd6 && a == 32'h00A00700) begin
            $display("FAIL: step %h, wanted %h got %h", ram_mem[15'h1000], ram_mem[15'h1001], ram_mem[15'h1002]);
            $finish;
        end
        if (!as_n && fc == 3'd6 && a == 32'h00A00600) begin
            // bytes up at $3000, longwords at $3100, bytes down at $3200
            if (!$test$plusargs("NOROM")) for (i = 0; i < 88; i = i + 1)
                if (ram_mem[15'h1800 + i] !== id[40 + i] || ram_mem[15'h1880 + i] !== id[40 + i] || ram_mem[15'h1900 + i] !== id[40 + i]) begin
                    $display("FAIL: declaration ROM word %0d: %h %h %h, wanted %h", i, ram_mem[15'h1800 + i], ram_mem[15'h1880 + i], ram_mem[15'h1900 + i], id[40 + i]);
                    $finish;
                end
            $display("PASS: %0d card cycles, %0d slot cycles, AS high %0d clocks at least, %0d clocks, SmartPort command %s", card_cycles, slot_cycles, shortest_gap, clocks, writes_seen ? "sent" : "none");
            $finish;
        end
        if (clocks > 24000000) begin
            $display("FAIL: timeout at step %h, a=%h as_n=%b rw=%b claim=%b, card cycles %0d, 65C02 at %h, capture %b status %h, fault %b", ram_mem[15'h1000], a, as_n, rw, claim, card_cycles, card.cpu_bus, card.cap_valid, card.cap_status, card.diagnostic_fault);
            $finish;
        end
    end
endmodule
