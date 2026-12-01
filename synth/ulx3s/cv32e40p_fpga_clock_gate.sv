// SPDX-FileCopyrightText: 2026 emmtrix Technologies GmbH
// SPDX-License-Identifier: Apache-2.0

// FPGA replacement for cv32e40p_sim_clock_gate.sv. Gating a clock in fabric
// logic would put a LUT into the clock tree, so the gate is bypassed and the
// core keeps its clock while sleeping. Clock gating in CV32E40P only saves
// power; the sleep unit does not rely on it for correct behaviour.

module cv32e40p_clock_gate (
    input  logic clk_i,
    input  logic en_i,
    input  logic scan_cg_en_i,
    output logic clk_o
);

    assign clk_o = clk_i;

endmodule
