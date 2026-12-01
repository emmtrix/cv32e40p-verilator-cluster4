// SPDX-FileCopyrightText: 2026 emmtrix Technologies GmbH
// SPDX-License-Identifier: Apache-2.0

// Register slice for the request half of a tb_mem port: a 2-entry FIFO whose
// upstream grant and downstream request both come from registers, so no
// combinational path crosses it in either direction. It accepts one request
// per cycle while it has room and adds one cycle of latency. Responses
// (rvalid/rdata) are not buffered and stay in request order, so the
// instantiating module passes them through unchanged. The optional side
// field travels with each request, e.g. the index of the requesting core.

module tb_req_slice #(
    parameter int unsigned SIDE_W = 1
) (
    input  logic                          clk_i,
    input  logic                          rst_ni,

    input  tb_mem_types_pkg::tb_mem_req_t up_req_i,
    input  logic [SIDE_W-1:0]             up_side_i,
    output logic                          up_gnt_o,

    output tb_mem_types_pkg::tb_mem_req_t down_req_o,
    output logic [SIDE_W-1:0]             down_side_o,
    input  logic                          down_gnt_i
);

    tb_mem_types_pkg::tb_mem_req_t entry_q [2];
    logic [SIDE_W-1:0]             side_q  [2];
    logic                          wptr_q;
    logic                          rptr_q;
    logic [1:0]                    count_q;

    logic push;
    logic pop;

    assign up_gnt_o = (count_q != 2'd2);
    assign push     = up_req_i.req && up_gnt_o;
    assign pop      = down_req_o.req && down_gnt_i;

    always_comb begin
        down_req_o     = entry_q[rptr_q];
        down_req_o.req = (count_q != 2'd0);
        down_side_o    = side_q[rptr_q];
    end

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            wptr_q  <= 1'b0;
            rptr_q  <= 1'b0;
            count_q <= '0;
        end else begin
            if (push) wptr_q <= !wptr_q;
            if (pop)  rptr_q <= !rptr_q;
            case ({push, pop})
                2'b10:   count_q <= count_q + 2'd1;
                2'b01:   count_q <= count_q - 2'd1;
                default: ;
            endcase
        end
    end

    // The payload has no reset; down_req_o.req masks stale entries.
    always_ff @(posedge clk_i) begin
        if (push) begin
            entry_q[wptr_q] <= up_req_i;
            side_q[wptr_q]  <= up_side_i;
        end
    end

endmodule
