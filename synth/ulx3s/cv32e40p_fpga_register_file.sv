// SPDX-FileCopyrightText: 2026 emmtrix Technologies GmbH
// SPDX-License-Identifier: Apache-2.0

// FPGA replacement for cv32e40p_register_file_ff.sv (FPU=0 or ZFINX=1 only).
// The flip-flop register file needs a write multiplexer per bit and three
// 32:1 read multiplexers, which costs several thousand LUTs per core. Here
// the registers live in distributed RAM instead:
//
// - one RAM bank per write port; Yosys replicates each bank per read port
// - a live value table (LVT) records which bank holds a register's latest
//   value; port B wins when both ports write the same register, as in the
//   original
// - a valid bit per register, cleared by reset, makes registers read as 0
//   until they are first written, matching the reset of the original
// - x0 always reads 0
//
// Reads are asynchronous and writes take effect at the clock edge, as in the
// original.

module cv32e40p_register_file #(
    parameter ADDR_WIDTH = 5,
    parameter DATA_WIDTH = 32,
    parameter FPU        = 0,
    parameter ZFINX      = 0
) (
    input logic clk,
    input logic rst_n,

    input logic scan_cg_en_i,

    input  logic [ADDR_WIDTH-1:0] raddr_a_i,
    output logic [DATA_WIDTH-1:0] rdata_a_o,

    input  logic [ADDR_WIDTH-1:0] raddr_b_i,
    output logic [DATA_WIDTH-1:0] rdata_b_o,

    input  logic [ADDR_WIDTH-1:0] raddr_c_i,
    output logic [DATA_WIDTH-1:0] rdata_c_o,

    input logic [ADDR_WIDTH-1:0] waddr_a_i,
    input logic [DATA_WIDTH-1:0] wdata_a_i,
    input logic                  we_a_i,

    input logic [ADDR_WIDTH-1:0] waddr_b_i,
    input logic [DATA_WIDTH-1:0] wdata_b_i,
    input logic                  we_b_i
);

    // Integer registers only. With FPU=1 and ZFINX=0, addresses with bit 5 set
    // select the FP registers, which this implementation does not have.
    localparam int unsigned NUM_WORDS = 32;

    logic [DATA_WIDTH-1:0] bank_a [NUM_WORDS];
    logic [DATA_WIDTH-1:0] bank_b [NUM_WORDS];
    logic [NUM_WORDS-1:0]  lvt_q;
    logic [NUM_WORDS-1:0]  valid_q;

    logic [4:0] waddr_a;
    logic [4:0] waddr_b;
    logic       wr_a;
    logic       wr_b;

    // Addresses with bit 5 set (FP registers) are never written.
    assign waddr_a = waddr_a_i[4:0];
    assign waddr_b = waddr_b_i[4:0];
    assign wr_a    = we_a_i && (ADDR_WIDTH < 6 || !waddr_a_i[ADDR_WIDTH-1]);
    assign wr_b    = we_b_i && (ADDR_WIDTH < 6 || !waddr_b_i[ADDR_WIDTH-1]);

    always_ff @(posedge clk) begin
        if (wr_a) bank_a[waddr_a] <= wdata_a_i;
    end

    always_ff @(posedge clk) begin
        if (wr_b) bank_b[waddr_b] <= wdata_b_i;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            lvt_q   <= '0;
            valid_q <= '0;
        end else begin
            if (wr_a) begin
                lvt_q[waddr_a]   <= 1'b0;
                valid_q[waddr_a] <= 1'b1;
            end
            if (wr_b) begin
                lvt_q[waddr_b]   <= 1'b1;
                valid_q[waddr_b] <= 1'b1;
            end
        end
    end

    function automatic logic [DATA_WIDTH-1:0] read_reg(input logic [ADDR_WIDTH-1:0] raddr,
                                                       input logic [DATA_WIDTH-1:0] data_a,
                                                       input logic [DATA_WIDTH-1:0] data_b,
                                                       input logic [NUM_WORDS-1:0]  lvt,
                                                       input logic [NUM_WORDS-1:0]  valid);
        logic [4:0] idx;
        idx = raddr[4:0];
        if ((ADDR_WIDTH >= 6 && raddr[ADDR_WIDTH-1]) || idx == 5'd0 || !valid[idx]) begin
            return '0;
        end
        return lvt[idx] ? data_b : data_a;
    endfunction

    assign rdata_a_o = read_reg(raddr_a_i, bank_a[raddr_a_i[4:0]], bank_b[raddr_a_i[4:0]], lvt_q, valid_q);
    assign rdata_b_o = read_reg(raddr_b_i, bank_a[raddr_b_i[4:0]], bank_b[raddr_b_i[4:0]], lvt_q, valid_q);
    assign rdata_c_o = read_reg(raddr_c_i, bank_a[raddr_c_i[4:0]], bank_b[raddr_c_i[4:0]], lvt_q, valid_q);

endmodule
