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

// Word-organized RAM with a read-only port A (instruction fetch) and a
// read/write port B (data) with byte enables. Both ports are word aligned and
// read synchronously. FPGA synthesis maps this form to block RAM; firmware
// images are loaded as 32-bit words (objcopy --verilog-data-width=4).

module dp_ram #(
    parameter int unsigned ADDR_WIDTH        = 8,
    parameter int unsigned INSTR_RDATA_WIDTH = 32,
    // Optional $readmemh image (32-bit words) loaded at elaboration, e.g. to
    // preload the block RAM for an FPGA build.
    parameter string       INIT_FILE         = ""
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

    localparam int unsigned WORDS       = 2 ** (ADDR_WIDTH - 2);
    localparam int unsigned INSTR_WORDS = INSTR_RDATA_WIDTH / 32;

    // no_rw_check leaves a port A read of the word that port B writes in the
    // same cycle undefined, as in the block RAM; otherwise Yosys duplicates
    // the memory to return the old data.
    (* no_rw_check *)
    logic [31:0]           mem [WORDS];
    logic [ADDR_WIDTH-3:0] word_a;
    logic [ADDR_WIDTH-3:0] word_b;

    initial begin
        if (INIT_FILE != "")
            $readmemh(INIT_FILE, mem);
    end

    assign word_a = addr_a_i[ADDR_WIDTH-1:2];
    assign word_b = addr_b_i[ADDR_WIDTH-1:2];

    always_ff @(posedge clk_i) begin
        for (int i = 0; i < INSTR_WORDS; i++)
            rdata_a_o[i*32 +: 32] <= mem[word_a + i];
    end

    always_ff @(posedge clk_i) begin
        if (en_b_i) begin
            if (we_b_i) begin
                for (int i = 0; i < 4; i++)
                    if (be_b_i[i]) mem[word_b][i*8 +: 8] <= wdata_b_i[i*8 +: 8];
            end else begin
                rdata_b_o <= mem[word_b];
            end
        end
    end

`ifndef SYNTHESIS
    initial begin
        if (INSTR_RDATA_WIDTH % 32 != 0)
            $fatal(1, "[dp_ram] INSTR_RDATA_WIDTH must be a multiple of 32");
    end
`endif

endmodule
