// SPDX-FileCopyrightText: 2026 emmtrix Technologies GmbH
// SPDX-License-Identifier: Apache-2.0

module tb_cv32e40p_cluster_wrapper #(
    parameter int unsigned NUM_CORES = 4,
    parameter int unsigned INSTR_RDATA_WIDTH = 32,
    parameter int unsigned RAM_ADDR_WIDTH = 26,
    parameter logic [31:0] BOOT_ADDR = 32'h00000080,
    parameter logic [31:0] DM_HALTADDRESS = 32'h1A110800,
    parameter int unsigned SPM_ADDR_WIDTH = 18,
    // Each scratchpad occupies a 2**SPM_STRIDE_WIDTH window; the part beyond
    // 2**SPM_ADDR_WIDTH is left unmapped and acts as a stack guard gap.
    parameter int unsigned SPM_STRIDE_WIDTH = 19,
    parameter logic [31:0] SPM_BASE_ADDR = 32'h1800_0000,
    parameter int unsigned SHARED_MEM_EXTRA_LATENCY = 20,
    parameter int unsigned DMA_QUEUE_SLOTS = 3,
    parameter bit          ICACHE_ENABLE = 1'b1,
    parameter int unsigned ICACHE_SIZE_BYTES = 4096,
    parameter int unsigned ICACHE_LINE_BYTES = 16,
    parameter int unsigned ICACHE_WAYS = 2,
    // Optional $readmemh image preloaded into the shared RAM.
    parameter string       RAM_INIT_FILE = "",
    // UART output of the print register (see tb_char_out).
    parameter bit          UART_ENABLE = 1'b0,
    parameter int unsigned UART_CLK_HZ = 25_000_000,
    parameter int unsigned UART_BAUD = 115_200
) (
    input  logic clk_i,
    input  logic rst_ni,
    input  logic fetch_enable_i,
    output logic [31:0] exit_value_o,
    output logic exit_valid_o,
    // Print register output as UART (8N1); idle high without UART_ENABLE.
    output logic uart_tx_o
);

    localparam int unsigned CORE_IDX_W = (NUM_CORES > 1) ? $clog2(NUM_CORES) : 1;
    localparam logic [31:0] SPM_END_ADDR = SPM_BASE_ADDR + (NUM_CORES * (1 << SPM_STRIDE_WIDTH));
    localparam int unsigned GLOBAL_DATA_EXTRA_LATENCY = SHARED_MEM_EXTRA_LATENCY;

    tb_mem_types_pkg::tb_mem_req_t core_instr_req [NUM_CORES];
    tb_mem_types_pkg::tb_mem_rsp_t core_instr_rsp [NUM_CORES];

    tb_mem_types_pkg::tb_mem_req_t core_shared_req [NUM_CORES];
    tb_mem_types_pkg::tb_mem_rsp_t core_shared_rsp [NUM_CORES];

    tb_mem_types_pkg::tb_mem_req_t instr_shared_req;
    tb_mem_types_pkg::tb_mem_rsp_t instr_shared_rsp;

    tb_mem_types_pkg::tb_mem_req_t data_shared_req;
    tb_mem_types_pkg::tb_mem_rsp_t data_shared_rsp;

    tb_mem_types_pkg::tb_mem_req_t mm_data_req;
    tb_mem_types_pkg::tb_mem_rsp_t mm_data_rsp;
    tb_mem_types_pkg::tb_mem_req_t mm_ram_req;
    logic [CORE_IDX_W-1:0]         mm_ram_core_idx;
    logic                          mm_slice_gnt;

    tb_mem_types_pkg::tb_mem_req_t remote_in_req [NUM_CORES];
    tb_mem_types_pkg::tb_mem_rsp_t remote_in_rsp [NUM_CORES];

    logic [31:0]                   irq_shared;

    logic [CORE_IDX_W-1:0] instr_req_idx;
    logic                  instr_req_valid;

    logic [CORE_IDX_W-1:0] data_req_idx;
    logic                  data_req_valid;

    logic                  data_req_is_spm;
    logic [CORE_IDX_W-1:0] data_req_spm_target;
    logic                  data_split_gnt;
    logic                  data_rsp_valid_raw;
    logic [31:0]           data_rsp_rdata_raw;
    logic                  data_pipe_valid;
    logic [31:0]           data_pipe_rdata;
    logic                  data_outstanding_q;
    logic                  data_pending_is_spm_q;
    logic [CORE_IDX_W-1:0] data_pending_spm_target_q;

`ifndef SYNTHESIS
    initial begin : checks
        if (SPM_STRIDE_WIDTH <= SPM_ADDR_WIDTH)
            $fatal(1, "[CLUSTER] SPM_STRIDE_WIDTH must be greater than SPM_ADDR_WIDTH (guard gap required)");
        if ((SPM_BASE_ADDR & ((NUM_CORES << SPM_STRIDE_WIDTH) - 1)) != 0)
            $fatal(1, "[CLUSTER] SPM_BASE_ADDR must be aligned to NUM_CORES * 2**SPM_STRIDE_WIDTH");
        if (INSTR_RDATA_WIDTH != 32)
            $fatal(1, "[CLUSTER] Struct refactor currently expects INSTR_RDATA_WIDTH=32");
    end
`endif

    genvar g_core;
    generate
        for (g_core = 0; g_core < NUM_CORES; g_core++) begin : core_gen
            tb_cv32e40p_cluster_core #(
                .NUM_CORES        (NUM_CORES),
                .CORE_ID          (g_core),
                .BOOT_ADDR        (BOOT_ADDR),
                .DM_HALTADDRESS   (DM_HALTADDRESS),
                .SPM_ADDR_WIDTH   (SPM_ADDR_WIDTH),
                .SPM_STRIDE_WIDTH (SPM_STRIDE_WIDTH),
                .SPM_BASE_ADDR    (SPM_BASE_ADDR),
                .DMA_QUEUE_SLOTS  (DMA_QUEUE_SLOTS),
                .ICACHE_ENABLE    (ICACHE_ENABLE),
                .ICACHE_SIZE_BYTES(ICACHE_SIZE_BYTES),
                .ICACHE_LINE_BYTES(ICACHE_LINE_BYTES),
                .ICACHE_WAYS      (ICACHE_WAYS)
            ) core_i (
                .clk_i              (clk_i),
                .rst_ni             (rst_ni),
                .fetch_enable_i     (fetch_enable_i),
                .irq_i              (irq_shared),
                .debug_req_i        (1'b0),
                .irq_ack_o          (),
                .irq_id_o           (),
                .instr_req_o        (core_instr_req[g_core]),
                .instr_rsp_i        (core_instr_rsp[g_core]),
                .shared_req_o       (core_shared_req[g_core]),
                .shared_rsp_i       (core_shared_rsp[g_core]),
                .remote_in_req_i    (remote_in_req[g_core]),
                .remote_in_rsp_o    (remote_in_rsp[g_core])
            );
        end
    endgenerate

    rr_arbiter #(
        .NUM_REQ(NUM_CORES)
    ) instr_arb_i (
        .clk_i      (clk_i),
        .rst_ni     (rst_ni),
        .req_mask_i ('1),
        .req_i      (core_instr_req),
        .rsp_o      (core_instr_rsp),
        .req_o      (instr_shared_req),
        .rsp_i      (instr_shared_rsp),
        .req_idx_o  (instr_req_idx),
        .req_valid_o(instr_req_valid)
    );

    rr_arbiter #(
        .NUM_REQ(NUM_CORES)
    ) data_arb_i (
        .clk_i      (clk_i),
        .rst_ni     (rst_ni),
        .req_mask_i ('1),
        .req_i      (core_shared_req),
        .rsp_o      (core_shared_rsp),
        .req_o      (data_shared_req),
        .rsp_i      (data_shared_rsp),
        .req_idx_o  (data_req_idx),
        .req_valid_o(data_req_valid)
    );

    assign data_req_is_spm =
        (data_shared_req.addr >= SPM_BASE_ADDR) &&
        (data_shared_req.addr <  SPM_END_ADDR) &&
        (data_shared_req.addr[SPM_STRIDE_WIDTH-1:SPM_ADDR_WIDTH] == '0);
    assign data_req_spm_target = data_shared_req.addr[SPM_STRIDE_WIDTH +: CORE_IDX_W];

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            data_outstanding_q <= 1'b0;
            data_pending_is_spm_q <= 1'b0;
            data_pending_spm_target_q <= '0;
        end else begin
            if (data_shared_req.req && data_split_gnt) begin
                data_outstanding_q <= 1'b1;
                data_pending_is_spm_q <= data_req_is_spm;
                data_pending_spm_target_q <= data_req_spm_target;
            end
            if (data_pipe_valid)
                data_outstanding_q <= 1'b0;
        end
    end

    always_comb begin
        mm_data_req = '0;
        data_split_gnt = 1'b0;
        data_rsp_valid_raw = 1'b0;
        data_rsp_rdata_raw = '0;

        for (int i = 0; i < NUM_CORES; i++) begin
            remote_in_req[i] = '0;
        end

        if (data_shared_req.req && !data_outstanding_q) begin
            if (data_req_is_spm) begin
                remote_in_req[data_req_spm_target] = data_shared_req;
                data_split_gnt = remote_in_rsp[data_req_spm_target].gnt;
            end else begin
                mm_data_req = data_shared_req;
                data_split_gnt = mm_slice_gnt;
            end
        end

        if (data_outstanding_q) begin
            if (data_pending_is_spm_q) begin
                data_rsp_valid_raw = remote_in_rsp[data_pending_spm_target_q].rvalid;
                data_rsp_rdata_raw = remote_in_rsp[data_pending_spm_target_q].rdata;
            end else begin
                data_rsp_valid_raw = mm_data_rsp.rvalid;
                data_rsp_rdata_raw = mm_data_rsp.rdata;
            end
        end else if (data_shared_req.req && data_split_gnt) begin
            if (data_req_is_spm) begin
                data_rsp_valid_raw = remote_in_rsp[data_req_spm_target].rvalid;
                data_rsp_rdata_raw = remote_in_rsp[data_req_spm_target].rdata;
            end else begin
                data_rsp_valid_raw = mm_data_rsp.rvalid;
                data_rsp_rdata_raw = mm_data_rsp.rdata;
            end
        end
    end

    tb_shared_latency_pipe #(
        .EXTRA_LATENCY(GLOBAL_DATA_EXTRA_LATENCY),
        .CORE_IDX_W   (1),
        .DATA_W       (32)
    ) data_pipe_i (
        .clk_i      (clk_i),
        .rst_ni     (rst_ni),
        .in_valid_i (data_rsp_valid_raw),
        .in_core_i  (1'b0),
        .in_data_i  (data_rsp_rdata_raw),
        .out_valid_o(data_pipe_valid),
        .out_core_o (),
        .out_data_o (data_pipe_rdata)
    );

    always_comb begin
        data_shared_rsp = '0;
        data_shared_rsp.gnt = data_split_gnt;
        data_shared_rsp.rvalid = data_pipe_valid;
        data_shared_rsp.rdata = data_pipe_rdata;
    end

    // Register slice in front of mm_ram's data port: separates the cluster
    // arbiter and address decoding from mm_ram's own decoding and the RAM.
    // The requesting core's index travels with the request; the event unit
    // in mm_ram uses it.
    tb_req_slice #(
        .SIDE_W(CORE_IDX_W)
    ) mm_data_slice_i (
        .clk_i      (clk_i),
        .rst_ni     (rst_ni),
        .up_req_i   (mm_data_req),
        .up_side_i  (data_req_idx),
        .up_gnt_o   (mm_slice_gnt),
        .down_req_o (mm_ram_req),
        .down_side_o(mm_ram_core_idx),
        .down_gnt_i (mm_data_rsp.gnt)
    );

    mm_ram #(
        .RAM_ADDR_WIDTH    (RAM_ADDR_WIDTH),
        .INSTR_RDATA_WIDTH (INSTR_RDATA_WIDTH),
        .NUM_CORES         (NUM_CORES),
        .RAM_INIT_FILE     (RAM_INIT_FILE),
        .UART_ENABLE       (UART_ENABLE),
        .UART_CLK_HZ       (UART_CLK_HZ),
        .UART_BAUD         (UART_BAUD)
    ) ram_i (
        .clk_i          (clk_i),
        .rst_ni         (rst_ni),

        .instr_req_i    (instr_shared_req.req),
        .instr_addr_i   (instr_shared_req.addr),
        .instr_rdata_o  (instr_shared_rsp.rdata),
        .instr_rvalid_o (instr_shared_rsp.rvalid),
        .instr_gnt_o    (instr_shared_rsp.gnt),

        .data_req_i     (mm_ram_req.req),
        .data_addr_i    (mm_ram_req.addr),
        .data_we_i      (mm_ram_req.we),
        .data_be_i      (mm_ram_req.be),
        .data_wdata_i   (mm_ram_req.wdata),
        .data_rdata_o   (mm_data_rsp.rdata),
        .data_rvalid_o  (mm_data_rsp.rvalid),
        .data_gnt_o     (mm_data_rsp.gnt),

        .irq_o          (irq_shared),

        .data_core_id_i (mm_ram_req.req ? {{(32-CORE_IDX_W){1'b0}}, mm_ram_core_idx} : '0),

        .exit_valid_o   (exit_valid_o),
        .exit_value_o   (exit_value_o),

        .uart_tx_o      (uart_tx_o)
    );

endmodule
