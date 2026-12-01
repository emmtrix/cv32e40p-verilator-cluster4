// SPDX-FileCopyrightText: 2026 emmtrix Technologies GmbH
// SPDX-License-Identifier: Apache-2.0

// Character output device behind the print register. Each accepted write
// prints its low byte to stdout in simulation and, with UART_ENABLE, sends it
// on uart_tx_o as 8N1 at BAUD through a FIFO_DEPTH-byte FIFO. write_ready_o
// is low while the FIFO is full, so the bus can stall the write; without the
// UART it is always high. write_ready_o comes from a register.

module tb_char_out #(
    parameter bit          UART_ENABLE = 1'b0,
    parameter int unsigned CLK_HZ      = 25_000_000,
    parameter int unsigned BAUD        = 115_200,
    parameter int unsigned FIFO_DEPTH  = 16   // power of two, at least 4
) (
    input  logic       clk_i,
    input  logic       rst_ni,

    input  logic       write_valid_i,
    input  logic [7:0] write_data_i,
    output logic       write_ready_o,

    output logic       uart_tx_o
);

    logic write_accept;
    assign write_accept = write_valid_i && write_ready_o;

`ifndef SYNTHESIS
    always_ff @(posedge clk_i) begin : print_stdout
        if (rst_ni && write_accept) begin
            $write("%c", write_data_i);
            $fflush();
        end
    end
`endif

    if (!UART_ENABLE) begin : gen_no_uart
        assign write_ready_o = 1'b1;
        assign uart_tx_o     = 1'b1;
    end else begin : gen_uart
        localparam int unsigned DIV   = (CLK_HZ + BAUD / 2) / BAUD;
        localparam int unsigned DIV_W = $clog2(DIV);
        localparam int unsigned PTR_W = $clog2(FIFO_DEPTH);

        // FIFO; the pointers carry an extra wrap bit.
        logic [7:0]     fifo_q [FIFO_DEPTH];
        logic [PTR_W:0] wptr_q, rptr_q;
        logic           ready_q;
        logic           pop;

        always_ff @(posedge clk_i) begin
            if (write_accept) fifo_q[wptr_q[PTR_W-1:0]] <= write_data_i;
        end

        // Transmitter: start bit, 8 data bits LSB first, stop bit; each bit
        // lasts DIV cycles.
        logic [9:0]       shift_q;
        logic [3:0]       bits_q;    // bits left to send, 0 = idle
        logic [DIV_W-1:0] baud_q;
        logic             tx_q;

        assign pop = (bits_q == 4'd0) && (wptr_q != rptr_q);

        always_ff @(posedge clk_i or negedge rst_ni) begin
            if (!rst_ni) begin
                wptr_q  <= '0;
                rptr_q  <= '0;
                ready_q <= 1'b0;
                shift_q <= '1;
                bits_q  <= '0;
                baud_q  <= '0;
                tx_q    <= 1'b1;
            end else begin
                if (write_accept) wptr_q <= wptr_q + 1'b1;
                if (pop)          rptr_q <= rptr_q + 1'b1;
                // Ready while at least two slots stay free, so the registered
                // ready never lets a write overflow the FIFO.
                ready_q <= (wptr_q + (PTR_W + 1)'(write_accept) - rptr_q - (PTR_W + 1)'(pop))
                           <= (PTR_W + 1)'(FIFO_DEPTH - 2);

                if (pop) begin
                    shift_q <= {1'b1, fifo_q[rptr_q[PTR_W-1:0]], 1'b0};
                    bits_q  <= 4'd10;
                    baud_q  <= '0;
                end else if (bits_q != 4'd0) begin
                    if (baud_q == DIV_W'(0)) begin
                        tx_q    <= shift_q[0];
                        shift_q <= {1'b1, shift_q[9:1]};
                    end
                    if (baud_q == DIV_W'(DIV - 1)) begin
                        baud_q <= '0;
                        bits_q <= bits_q - 4'd1;
                    end else begin
                        baud_q <= baud_q + 1'b1;
                    end
                end
            end
        end

        assign write_ready_o = ready_q;
        assign uart_tx_o     = tx_q;
    end

endmodule
