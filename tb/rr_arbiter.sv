// SPDX-FileCopyrightText: 2026 emmtrix Technologies GmbH
// SPDX-License-Identifier: Apache-2.0

module rr_arbiter #(
    parameter int unsigned NUM_REQ = 4,
    parameter int unsigned IDX_W = (NUM_REQ > 1) ? $clog2(NUM_REQ) : 1,
    parameter int unsigned FIFO_DEPTH = 32,
    parameter int unsigned FIFO_PTR_W = $clog2(FIFO_DEPTH)
) (
    input  logic                            clk_i,
    input  logic                            rst_ni,
    input  logic [NUM_REQ-1:0]              req_mask_i,

    input  tb_mem_types_pkg::tb_mem_req_t   req_i [NUM_REQ],
    output tb_mem_types_pkg::tb_mem_rsp_t   rsp_o [NUM_REQ],

    output tb_mem_types_pkg::tb_mem_req_t   req_o,
    input  tb_mem_types_pkg::tb_mem_rsp_t   rsp_i,

    output logic [IDX_W-1:0]                req_idx_o,
    output logic                            req_valid_o
);

    // The FIFO pointers are FIFO_PTR_W bits wide and wrap by overflowing, so
    // they only cover the whole FIFO when FIFO_DEPTH is a power of two. A depth
    // of 1 would make the pointers zero bits wide.
    if (FIFO_DEPTH < 2 || (FIFO_DEPTH & (FIFO_DEPTH - 1)) != 0 ||
        FIFO_PTR_W != $clog2(FIFO_DEPTH)) begin : g_bad_fifo_depth
        $fatal(1, "rr_arbiter: FIFO_DEPTH (%0d) must be a power of two >= 2 and FIFO_PTR_W (%0d) must be $clog2(FIFO_DEPTH)",
               FIFO_DEPTH, FIFO_PTR_W);
    end

    logic [IDX_W-1:0] rr_q;

    logic [IDX_W-1:0] rsp_fifo [FIFO_DEPTH-1:0];
    logic [FIFO_PTR_W-1:0] rsp_wptr_q;
    logic [FIFO_PTR_W-1:0] rsp_rptr_q;
    logic [FIFO_PTR_W:0]   rsp_count_q;

    logic                  rsp_full;
    logic                  rsp_push;
    logic                  rsp_pop;
    logic [IDX_W-1:0]      rsp_pop_idx;

    // Every granted request needs a FIFO slot to route its response back. With
    // the FIFO full, stop arbitrating so no request reaches the downstream
    // port and no requester sees a grant until a response frees a slot.
    assign rsp_full = (rsp_count_q == (FIFO_PTR_W+1)'(FIFO_DEPTH));

    // All array indices below are loop constants. Indexing the request and
    // response arrays with a computed index instead makes synthesis build a
    // multiplier and a wide shifter for every access.
    always_comb begin
        req_idx_o   = rr_q;
        req_valid_o = 1'b0;

        // Search starting at rr_q, wrapping around.
        if (!rsp_full) begin
            for (int unsigned start = 0; start < NUM_REQ; start++) begin
                if (rr_q == IDX_W'(start)) begin
                    for (int unsigned ofs = 0; ofs < NUM_REQ; ofs++) begin
                        if (!req_valid_o && req_i[(start + ofs) % NUM_REQ].req &&
                            req_mask_i[(start + ofs) % NUM_REQ]) begin
                            req_valid_o = 1'b1;
                            req_idx_o   = IDX_W'((start + ofs) % NUM_REQ);
                        end
                    end
                end
            end
        end

        req_o = '0;
        for (int unsigned i = 0; i < NUM_REQ; i++) begin
            if (req_valid_o && req_idx_o == IDX_W'(i)) begin
                req_o = req_i[i];
            end
        end

        for (int unsigned i = 0; i < NUM_REQ; i++) begin
            rsp_o[i] = '0;
            if (req_valid_o && rsp_i.gnt && req_idx_o == IDX_W'(i)) begin
                rsp_o[i].gnt = 1'b1;
            end
            if (rsp_pop && rsp_pop_idx == IDX_W'(i)) begin
                rsp_o[i].rvalid = 1'b1;
                rsp_o[i].rdata  = rsp_i.rdata;
            end
        end
    end

    assign rsp_push    = req_valid_o && rsp_i.gnt;
    assign rsp_pop     = rsp_i.rvalid && (rsp_count_q != 0);
    assign rsp_pop_idx = rsp_fifo[rsp_rptr_q];

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            rr_q         <= '0;
            rsp_wptr_q   <= '0;
            rsp_rptr_q   <= '0;
            rsp_count_q  <= '0;
        end else begin
            if (rsp_push) begin
                rsp_fifo[rsp_wptr_q] <= req_idx_o;
                rsp_wptr_q <= rsp_wptr_q + 1'b1;
            end
            if (rsp_pop)
                rsp_rptr_q <= rsp_rptr_q + 1'b1;

            case ({rsp_push, rsp_pop})
                2'b10: rsp_count_q <= rsp_count_q + 1'b1;
                2'b01: rsp_count_q <= rsp_count_q - 1'b1;
                default: ;
            endcase

            if (rsp_push) begin
                if (req_idx_o == IDX_W'(NUM_REQ - 1)) rr_q <= '0;
                else rr_q <= req_idx_o + 1'b1;
            end
        end
    end

endmodule
