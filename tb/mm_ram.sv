// Copyright 2017 Embecosm Limited <www.embecosm.com>
// Copyright and related rights are licensed under the Solderpad Hardware
// License, Version 0.51 (the "License"); you may not use this file except in
// compliance with the License.  You may obtain a copy of the License at
// http://solderpad.org/licenses/SHL-0.51. Unless required by applicable law
// or agreed to in writing, software, hardware and materials distributed under
// this License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR
// CONDITIONS OF ANY KIND, either express or implied. See the License for the
// specific language governing permissions and limitations under the License.

// RAM and MM wrapper for RI5CY
// Contributor: Jeremy Bennett <jeremy.bennett@embecosm.com>
//              Robert Balas <balasr@student.ethz.ch>
//
// Shared RAM behind the cluster's instruction and data ports, plus the
// memory-mapped registers the firmware uses:
//
//   0x1000_0000          print a character (tb_char_out: stdout in
//                        simulation, optionally a UART on uart_tx_o)
//   0x1500_2000..2084    event unit (barriers, events)
//   0x2000_0004          exit with the written value
//
// Every request is granted immediately and answered in the following cycle,
// except a print write, which waits while the UART FIFO is full.

module mm_ram #(
    parameter int unsigned RAM_ADDR_WIDTH    = 16,
    parameter int unsigned INSTR_RDATA_WIDTH = 32,
    parameter int unsigned IRQ_WIDTH         = 32,
    parameter int unsigned NUM_CORES         = 4,
    // Optional $readmemh image (32-bit words) preloaded into the RAM.
    parameter string       RAM_INIT_FILE     = "",
    // UART output of the print register (see tb_char_out).
    parameter bit          UART_ENABLE       = 1'b0,
    parameter int unsigned UART_CLK_HZ       = 25_000_000,
    parameter int unsigned UART_BAUD         = 115_200
) (
    input  logic                         clk_i,
    input  logic                         rst_ni,

    input  logic                         instr_req_i,
    input  logic [31:0]                  instr_addr_i,
    output logic [INSTR_RDATA_WIDTH-1:0] instr_rdata_o,
    output logic                         instr_rvalid_o,
    output logic                         instr_gnt_o,

    input  logic                         data_req_i,
    input  logic [31:0]                  data_addr_i,
    input  logic                         data_we_i,
    input  logic [3:0]                   data_be_i,
    input  logic [31:0]                  data_wdata_i,
    output logic [31:0]                  data_rdata_o,
    output logic                         data_rvalid_o,
    output logic                         data_gnt_o,

    output logic [IRQ_WIDTH-1:0]         irq_o,

    input  logic [31:0]                  data_core_id_i,

    output logic                         exit_valid_o,
    output logic [31:0]                  exit_value_o,

    // Print register output as UART (8N1); idle high without UART_ENABLE.
    output logic                         uart_tx_o
);

    localparam logic [31:0] MMADDR_PRINT           = 32'h1000_0000;
    localparam logic [31:0] MMADDR_EXIT            = 32'h2000_0004;
    localparam logic [31:0] MMADDR_EU_BASE         = 32'h1500_2000;
    localparam logic [31:0] MMADDR_EU_WAIT_BARRIER = MMADDR_EU_BASE + 32'h0000;
    localparam logic [31:0] MMADDR_EU_SET_BARRIER  = MMADDR_EU_BASE + 32'h0040;
    localparam logic [31:0] MMADDR_EU_EVT_WAIT     = MMADDR_EU_BASE + 32'h0080;
    localparam logic [31:0] MMADDR_EU_GPEVT_CLEAR  = MMADDR_EU_BASE + 32'h0084;

    localparam int unsigned EU_BAR_IRQ_ID = 30;

    // Data port address decode
    logic data_access;
    logic data_is_ram;
    logic data_is_print;
    logic data_is_exit;
    logic data_is_eu_wait_barrier;
    logic data_is_eu_set_barrier;
    logic data_is_eu_evt_wait;
    logic data_is_eu_gpevt_clear;
    logic data_is_eu_read;

    assign data_access             = data_req_i && data_gnt_o;
    assign data_is_ram             = data_addr_i < 32'(2 ** RAM_ADDR_WIDTH);
    assign data_is_print           = data_addr_i == MMADDR_PRINT;
    assign data_is_exit            = data_addr_i == MMADDR_EXIT;
    assign data_is_eu_wait_barrier = data_addr_i == MMADDR_EU_WAIT_BARRIER;
    assign data_is_eu_set_barrier  = data_addr_i == MMADDR_EU_SET_BARRIER;
    assign data_is_eu_evt_wait     = data_addr_i == MMADDR_EU_EVT_WAIT;
    assign data_is_eu_gpevt_clear  = data_addr_i == MMADDR_EU_GPEVT_CLEAR;
    // Reads return the configured barrier (set-barrier) or this core's event
    // status (event-wait).
    assign data_is_eu_read         = data_is_eu_evt_wait || data_is_eu_set_barrier;

    // Character output
    logic print_ready;

    tb_char_out #(
        .UART_ENABLE(UART_ENABLE),
        .CLK_HZ     (UART_CLK_HZ),
        .BAUD       (UART_BAUD)
    ) char_out_i (
        .clk_i        (clk_i),
        .rst_ni       (rst_ni),
        .write_valid_i(data_access && data_we_i && data_is_print),
        .write_data_i (data_wdata_i[7:0]),
        .write_ready_o(print_ready),
        .uart_tx_o    (uart_tx_o)
    );

    // Exit register
    assign exit_valid_o = data_access && data_we_i && data_is_exit;
    assign exit_value_o = data_wdata_i;

    // Event unit
    logic [31:0] eu_read_rdata;
    logic        eu_bar_irq;

    tb_event_unit #(
        .NUM_CORES(NUM_CORES)
    ) eu_i (
        .clk_i             (clk_i),
        .rst_ni            (rst_ni),
        .bar_notify_valid_i(data_access && data_we_i && data_is_eu_wait_barrier),
        .bar_notify_wdata_i(data_wdata_i),
        .bar_setup_valid_i (data_access && data_we_i && data_is_eu_set_barrier),
        .bar_setup_wdata_i (data_wdata_i),
        .evt_clear_valid_i (data_access && data_we_i && data_is_eu_gpevt_clear),
        .evt_clear_wdata_i (data_wdata_i),
        .read_req_i        (data_access && !data_we_i && data_is_eu_read),
        .read_wait_i       (data_is_eu_evt_wait),
        .read_core_id_i    (data_core_id_i),
        .read_rdata_o      (eu_read_rdata),
        .irq_o             (eu_bar_irq)
    );

    assign irq_o = IRQ_WIDTH'(eu_bar_irq) << EU_BAR_IRQ_ID;

    // RAM
    logic [INSTR_RDATA_WIDTH-1:0] ram_instr_rdata;
    logic [31:0]                  ram_data_rdata;

    dp_ram #(
        .ADDR_WIDTH        (RAM_ADDR_WIDTH),
        .INSTR_RDATA_WIDTH (INSTR_RDATA_WIDTH),
        .INIT_FILE         (RAM_INIT_FILE)
    ) dp_ram_i (
        .clk_i     (clk_i),

        .addr_a_i  (instr_addr_i[RAM_ADDR_WIDTH-1:0]),
        .rdata_a_o (ram_instr_rdata),

        .en_b_i    (data_access && data_is_ram),
        .addr_b_i  (data_addr_i[RAM_ADDR_WIDTH-1:0]),
        .wdata_b_i (data_wdata_i),
        .rdata_b_o (ram_data_rdata),
        .we_b_i    (data_we_i),
        .be_b_i    (data_be_i)
    );

    // Handshake: grant at once (a print write only while the character
    // output is ready), respond one cycle later. Writes and reads from
    // anything but RAM and the event unit return zero.
    typedef enum logic [1:0] {RSP_ZERO, RSP_RAM, RSP_EU} rsp_sel_e;

    rsp_sel_e data_rsp_sel_q;
    logic     data_rvalid_q;
    logic     instr_rvalid_q;

    assign instr_gnt_o = instr_req_i;
    assign data_gnt_o  = data_req_i && !(data_we_i && data_is_print && !print_ready);

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            instr_rvalid_q <= 1'b0;
            data_rvalid_q  <= 1'b0;
            data_rsp_sel_q <= RSP_ZERO;
        end else begin
            instr_rvalid_q <= instr_req_i;
            data_rvalid_q  <= data_access;
            if (data_access) begin
                if (data_we_i)
                    data_rsp_sel_q <= RSP_ZERO;
                else if (data_is_ram)
                    data_rsp_sel_q <= RSP_RAM;
                else if (data_is_eu_read)
                    data_rsp_sel_q <= RSP_EU;
                else
                    data_rsp_sel_q <= RSP_ZERO;
            end
        end
    end

    assign instr_rvalid_o = instr_rvalid_q;
    assign instr_rdata_o  = ram_instr_rdata;

    assign data_rvalid_o = data_rvalid_q;
    always_comb begin
        case (data_rsp_sel_q)
            RSP_RAM: data_rdata_o = ram_data_rdata;
            RSP_EU:  data_rdata_o = eu_read_rdata;
            default: data_rdata_o = '0;
        endcase
    end

`ifndef SYNTHESIS
    // Unmapped data accesses (including the scratchpad guard gaps, which the
    // cluster routes here) terminate the simulation. CV32E40P has no bus-error
    // input, so this is the testbench's stand-in for an access fault.
    logic data_addr_mapped;
    assign data_addr_mapped = data_is_ram || data_is_print || data_is_exit ||
                              data_is_eu_wait_barrier || data_is_eu_set_barrier ||
                              data_is_eu_evt_wait || data_is_eu_gpevt_clear;

    always_ff @(posedge clk_i) begin : unmapped_access_check
        if (rst_ni && data_access && !data_addr_mapped)
            $fatal(1, "[TB] UNMAPPED %s ACCESS addr=0x%08x",
                   data_we_i ? "WRITE" : "READ", data_addr_i);
    end
`endif

endmodule
