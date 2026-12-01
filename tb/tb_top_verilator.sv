// SPDX-FileCopyrightText: 2024 emmtrix Technologies GmbH
// SPDX-License-Identifier: Apache-2.0

module tb_top_verilator #(
    // Per-core instruction cache (set from the Makefile via -G).
    parameter bit          ICACHE_ENABLE = 1'b1,
    parameter int unsigned ICACHE_SIZE_BYTES = 4096,
    parameter int unsigned ICACHE_LINE_BYTES = 16,
    parameter int unsigned ICACHE_WAYS = 2
) (
    input logic clk_i,
    input logic rst_ni,
    input logic fetch_enable_i,
    // Firmware exit request; also keeps the design observable for synthesis.
    output logic exit_valid_o,
    output logic [31:0] exit_value_o
);

    // Firmware loading, the cycle limit and the exit checks only exist in
    // simulation.
`ifndef SYNTHESIS
    int unsigned cycle_cnt_q;

    initial begin : load_prog
        logic [1023:0] firmware;
        if ($value$plusargs("firmware=%s", firmware)) begin
            $display("[TB] loading shared firmware image: %0s", firmware);
            $readmemh(firmware, tb_cv32e40p_cluster_wrapper_i.ram_i.dp_ram_i.mem);
        end else begin
            $fatal(1, "[TB] +firmware=<hex> plusarg is required");
        end
    end

    always_ff @(posedge clk_i or negedge rst_ni) begin
        int maxcycles;
        if (!rst_ni) begin
            cycle_cnt_q <= 0;
        end else begin
            cycle_cnt_q <= cycle_cnt_q + 1;
            if ($value$plusargs("maxcycles=%d", maxcycles)) begin
                if (cycle_cnt_q >= maxcycles) begin
                    $fatal(1, "[TB] max cycle limit reached (%0d)", maxcycles);
                end
            end
        end
    end

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
        end else begin
            if (exit_valid_o) begin
                if (exit_value_o == 0) begin
                    $display("[TB] CLUSTER EXIT SUCCESS");
                    $finish;
                end else begin
                    $fatal(1, "[TB] CLUSTER EXIT FAILURE: %0d", exit_value_o);
                end
            end
        end
    end
`endif

    tb_cv32e40p_cluster_wrapper #(
        .ICACHE_ENABLE    (ICACHE_ENABLE),
        .ICACHE_SIZE_BYTES(ICACHE_SIZE_BYTES),
        .ICACHE_LINE_BYTES(ICACHE_LINE_BYTES),
        .ICACHE_WAYS      (ICACHE_WAYS)
    ) tb_cv32e40p_cluster_wrapper_i (
        .clk_i(clk_i),
        .rst_ni(rst_ni),
        .fetch_enable_i(fetch_enable_i),
        .exit_valid_o(exit_valid_o),
        .exit_value_o(exit_value_o),
        // The print register goes to stdout; the UART is off.
        .uart_tx_o()
    );

endmodule
