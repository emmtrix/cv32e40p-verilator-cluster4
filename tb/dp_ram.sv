// Copyright 2015 ETH Zurich and University of Bologna.
// Copyright 2017 Embecosm Limited <www.embecosm.com>
// Copyright and related rights are licensed under the Solderpad Hardware
// License, Version 0.51 (the "License"); you may not use this file except in
// compliance with the License.  You may obtain a copy of the License at
// http://solderpad.org/licenses/SHL-0.51. Unless required by applicable law
// or agreed to in writing, software, hardware and materials distributed under
// this License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR
// CONDITIONS OF ANY KIND, either express or implied. See the License for the
// specific language governing permissions and limitations under the License.

// Byte-addressed RAM with a read-only port A (instruction fetch) and a
// read/write port B (data). Both ports are word aligned and read synchronously.

module dp_ram #(
    parameter int unsigned ADDR_WIDTH        = 8,
    parameter int unsigned INSTR_RDATA_WIDTH = 32
) (
    input  logic                         clk_i,

    input  logic [ADDR_WIDTH-1:0]        addr_a_i,
    output logic [INSTR_RDATA_WIDTH-1:0] rdata_a_o,

    input  logic                         en_b_i,
    input  logic [ADDR_WIDTH-1:0]        addr_b_i,
    input  logic [31:0]                  wdata_b_i,
    output logic [31:0]                  rdata_b_o,
    input  logic                         we_b_i,
    input  logic [3:0]                   be_b_i
);

    localparam int unsigned BYTES = 2 ** ADDR_WIDTH;

    logic [7:0]            mem [BYTES];
    logic [ADDR_WIDTH-1:0] addr_a_int;
    logic [ADDR_WIDTH-1:0] addr_b_int;

    assign addr_a_int = {addr_a_i[ADDR_WIDTH-1:2], 2'b0};
    assign addr_b_int = {addr_b_i[ADDR_WIDTH-1:2], 2'b0};

    always_ff @(posedge clk_i) begin
        for (int i = 0; i < INSTR_RDATA_WIDTH / 8; i++)
            rdata_a_o[i*8 +: 8] <= mem[addr_a_int + i];

        if (en_b_i) begin
            if (we_b_i) begin
                for (int i = 0; i < 4; i++)
                    if (be_b_i[i]) mem[addr_b_int + i] <= wdata_b_i[i*8 +: 8];
            end else begin
                for (int i = 0; i < 4; i++)
                    rdata_b_o[i*8 +: 8] <= mem[addr_b_int + i];
            end
        end
    end

endmodule
