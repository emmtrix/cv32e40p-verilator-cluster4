// SPDX-FileCopyrightText: 2026 emmtrix Technologies GmbH
// SPDX-License-Identifier: Apache-2.0

// ULX3S board top for the 4-core cluster. Runs the cluster from the 25 MHz
// on-board oscillator and shows its status on the LEDs. The shared RAM and the
// scratchpads are shrunk so that they fit into the ECP5's block RAM.
//
// btn[0] (PWR, active low) resets the cluster; a power-on reset is generated
// after configuration as well.
//
// The print register (0x1000_0000) goes out on the FTDI UART (ftdi_rxd,
// 115200 8N1 by default, see tb_char_out); cores stall on print writes while
// its FIFO is full.
//
// LEDs: 0 exit seen, 1 exit code 0, 2 exit code not 0,
//       7 heartbeat (about 1.5 Hz).

module ulx3s_top #(
    parameter int unsigned RAM_ADDR_WIDTH    = 17,
    parameter int unsigned SPM_ADDR_WIDTH    = 14,
    parameter bit          ICACHE_ENABLE     = 1'b0,
    parameter int unsigned ICACHE_SIZE_BYTES = 4096,
    parameter int unsigned ICACHE_LINE_BYTES = 16,
    parameter int unsigned ICACHE_WAYS       = 2,
    parameter int unsigned UART_BAUD         = 115_200,
    // Firmware image ($readmemh, 32-bit words) preloaded into the shared RAM.
    parameter string       RAM_INIT_FILE     = ""
) (
    input  logic       clk_25mhz,
    input  logic [6:0] btn,
    output logic [7:0] led,
    output logic       ftdi_rxd,   // UART TX towards the FTDI chip
    output logic       wifi_gpio0
);

    // Keep the ESP32 from resetting the board.
    assign wifi_gpio0 = 1'b1;

    logic clk;
    assign clk = clk_25mhz;

    // Power-on reset and button reset, released synchronously.
    logic [3:0] por_cnt_q = '0;
    logic       rst_n_q   = 1'b0;

    always_ff @(posedge clk) begin
        if (!btn[0]) begin
            por_cnt_q <= '0;
            rst_n_q   <= 1'b0;
        end else if (por_cnt_q != '1) begin
            por_cnt_q <= por_cnt_q + 1'b1;
            rst_n_q   <= 1'b0;
        end else begin
            rst_n_q   <= 1'b1;
        end
    end

    logic        exit_valid;
    logic [31:0] exit_value;

    tb_cv32e40p_cluster_wrapper #(
        .RAM_ADDR_WIDTH   (RAM_ADDR_WIDTH),
        .SPM_ADDR_WIDTH   (SPM_ADDR_WIDTH),
        .ICACHE_ENABLE    (ICACHE_ENABLE),
        .ICACHE_SIZE_BYTES(ICACHE_SIZE_BYTES),
        .ICACHE_LINE_BYTES(ICACHE_LINE_BYTES),
        .ICACHE_WAYS      (ICACHE_WAYS),
        .RAM_INIT_FILE    (RAM_INIT_FILE),
        .UART_ENABLE      (1'b1),
        .UART_CLK_HZ      (25_000_000),
        .UART_BAUD        (UART_BAUD)
    ) cluster_i (
        .clk_i         (clk),
        .rst_ni        (rst_n_q),
        .fetch_enable_i(1'b1),
        .exit_valid_o  (exit_valid),
        .exit_value_o  (exit_value),
        .uart_tx_o     (ftdi_rxd)
    );

    // The exit request is a single-cycle pulse; hold it for the LEDs.
    logic        exit_q, exit_ok_q;
    logic [23:0] heartbeat_q;

    always_ff @(posedge clk) begin
        if (!rst_n_q) begin
            exit_q      <= 1'b0;
            exit_ok_q   <= 1'b0;
            heartbeat_q <= '0;
        end else begin
            heartbeat_q <= heartbeat_q + 1'b1;
            if (exit_valid) begin
                exit_q    <= 1'b1;
                exit_ok_q <= (exit_value == 32'd0);
            end
        end
    end

    assign led = {heartbeat_q[23], 4'b0000, exit_q && !exit_ok_q, exit_ok_q, exit_q};

endmodule
