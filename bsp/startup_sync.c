// SPDX-FileCopyrightText: 2026 Embecosm Limited
// SPDX-License-Identifier: Apache-2.0

/*
 * Hart 0 alone clears .bss and runs __libc_init_array, so the other harts must
 * not enter main() until that's done.
 *
 * The "ready" flag is the event unit's barrier configuration register, which
 * the hardware reset clears. A flag in RAM would not work with arbitrary
 * initial RAM contents, e.g. after a reset on an FPGA, where the RAM still
 * holds the value from the previous run.
 */

#include <stdint.h>

#include "cluster_sync.h"

void crt0_hart0_signal_ready(void) {
    uint32_t all_cores_mask = (NUM_CORES >= 32u) ? 0xFFFFFFFFu : ((1u << NUM_CORES) - 1u);

    cl_fence();
    /* The same configuration as cl_barrier_init(); never 0. */
    cl_barrier_setup(0u, NUM_CORES, all_cores_mask);
    cl_fence();
}

void crt0_wait_ready(void) {
    while (cl_mmio_read(CL_EU_SET_BARRIER_ADDR) == 0u) {
        /* Poll rarely: every poll goes through the shared data port, which
           hart 0 needs for the initialization. */
        for (volatile uint32_t i = 0; i < 64u; i++) {
        }
    }
    cl_fence();
}
