// SPDX-FileCopyrightText: 2024 emmtrix Technologies GmbH
// SPDX-License-Identifier: Apache-2.0

// Single-port scratchpad SRAM with byte-enable writes.
// Runs at core clock frequency; one read or write per cycle.
// Read data is registered and available the cycle after en_i is asserted.

module scratchpad_ram #(
    parameter int unsigned ADDR_WIDTH = 12   // default 4 KB
) (
    input  logic                    clk_i,
    input  logic                    en_i,
    input  logic                    we_i,
    input  logic [3:0]              be_i,
    input  logic [ADDR_WIDTH-1:0]   addr_i,
    input  logic [31:0]             wdata_i,
    output logic [31:0]             rdata_o
);

    localparam int unsigned NUM_WORDS = 2**(ADDR_WIDTH-2);

    // Word-organized storage with byte-enable writes, which FPGA synthesis
    // maps to block RAM.
    logic [31:0]           mem [NUM_WORDS];
    logic [ADDR_WIDTH-3:0] word;

    always_comb word = addr_i[ADDR_WIDTH-1:2];

    always @(posedge clk_i) begin
        if (en_i) begin
            if (we_i) begin
                for (int i = 0; i < 4; i++) begin
                    if (be_i[i]) mem[word][i*8 +: 8] <= wdata_i[i*8 +: 8];
                end
            end

            rdata_o <= mem[word];
        end
    end

endmodule
