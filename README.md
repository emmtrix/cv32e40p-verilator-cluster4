# CV32E40P 4-Core Standalone Verilator Testbench

A standalone testbench for a 4-core CV32E40P cluster.

![Arch](arch.svg)

- 4 CV32E40P cores
- 64MB Shared Memory, 20 Cycle Latency
- Each core has a 256kB scratchpad memory, local path fast
- Each core has a private 4kB instruction cache (2-way, LRU, 16B lines, `tb/tb_icache.sv`): hits take 1 cycle, misses refill the line through the single shared fetch port, and `fence.i` (not a plain `fence`) invalidates it; configure with `make ICACHE=0|1 ICACHE_SIZE=4096 ICACHE_LINE=16 ICACHE_WAYS=2`
- Each scratchpad memory is accessible by all cores
- Register slices (`tb/tb_req_slice.sv`) sit on each core's shared data and fetch ports and in front of the shared memory's data port, so no combinational path runs from a core through the interconnect. Each adds a cycle of latency: one for remote-scratchpad accesses and fetches from the shared memory, two for data accesses to the shared memory

## Memory Map

Defaults: `NUM_CORES=4`, `RAM_ADDR_WIDTH=26`, `SPM_ADDR_WIDTH=18`, `SPM_STRIDE_WIDTH=19`, `STACK_SIZE=16384`.
Address decoding lives in `tb/mm_ram.sv`, `tb/tb_cv32e40p_cluster_core.sv` and `tb/tb_cv32e40p_cluster_wrapper.sv`.

| Address range | Size | Target |
|---|---|---|
| `0x0000_0000` - `0x03FF_FFFF` | 64 MiB | Shared RAM: vectors at `0x0`, boot at `0x80`, code/data, heap (linker uses the first 4 MiB) |
| `0x1000_0000` | 4 B | Print (`tb/tb_char_out.sv`: stdout in simulation, UART on the ULX3S) |
| `0x1500_2000` - `0x1500_2084` | | Event unit (barriers) |
| `0x1500_3000` - `0x1500_3018` | | Per-core DMA (each core sees its own engine) |
| `0x1800_0000` + n * `0x8_0000` | 256 KiB | Scratchpad of core n (n = 0..3) |
| `0x1804_0000` + n * `0x8_0000` | 256 KiB | Unmapped guard gap after scratchpad n |
| `0x2000_0004` | 4 B | Exit (write the exit code) |

Any data access outside these regions, including the guard gaps, stops the simulation with `[TB] UNMAPPED READ/WRITE ACCESS addr=...`.
CV32E40P has no bus-error input, so this testbench check stands in for an access fault.

### Stacks

Each core's stack lives at the start of its own scratchpad:

```
SPM_ADDR(n)                      SPM_DATA_ADDR(n)                    SPM_ADDR(n) + 256 KiB
|<-- stack (STACK_SIZE) --------->|<-- usable scratchpad data ------->|<-- guard gap (256 KiB) -->
         grows down from SPM_DATA_ADDR(n)
```

The initial `sp` is `SPM_ADDR(n) + STACK_SIZE`. A stack overflow runs into the guard gap of core n-1 (or below `0x1800_0000` for core 0) and stops the simulation.
Use `SPM_DATA_ADDR(core)` / `SPM_DATA_PTR(core)` / `SPM_DATA_SIZE` from `sw/cluster_sync.h` for scratchpad data. Writing at `SPM_ADDR(core)` clobbers that core's stack.
The linker exports the same offset as `__spm_data_offset` (equal to `__stack_size`).

The stack size is configurable with `make STACK_SIZE=<bytes>` (a positive multiple of 16, at most 256 KiB). It is passed to both the linker (`__stack_size`) and the compiler (`CL_STACK_SIZE`), and changing it rebuilds the firmware.

## Prerequisites

- Verilator in `PATH`
- CORE-V toolchain in `/opt/corev`

## Run

```sh
cd cv32e40p-verilator-cluster4
git submodule update --init --recursive
make run
```

## Pytest

The repository includes a pytest-based smoke test that builds the Verilator model and runs the example applications in `sw/`:

```sh
pytest -v
```

Default app expected output includes:

- `SHARED MEM DEMO PASS sum=10`
- `[TB] CLUSTER EXIT SUCCESS`

Note: stdout characters from 4 cores are written to the same MMIO location and may interleave.

## Low-power wait hint

`sw/cluster_sync.h` supports an optional `wfi` wait hint (`USE_WFI_WAIT=1`).
By default it is disabled for safety because CV32E40P `wfi` can enter sleep if no wake interrupt is configured.

This behavior is documented in CV32E40P sleep docs:

- `cv32e40p/docs/source/sleep.rst`

## Useful targets

- `make firmware` : build `build/fw/shared-memory-demo.elf` and `build/fw/shared-memory-demo.hex` (32-bit words, as the RAM is word-organized)
- `make APP=hello-world firmware` : build an alternate app source from `sw/hello-world.c`
- `make APP=reduction-demo run` : parallel reduction demo
- `make APP=tiled-matmul-demo run` : tiled matrix multiplication demo
- `make APP=dma-demo run` : DMA memcpy demo (128-element copy and verify)
- `make APP=perfcounter-demo run` : use `mhpmcounter3` to compare pipeline stall counts for shared memory vs local scratchpad loads
- `make APP=barrier-skew-demo run MAXCYCLES=20000000` : barrier stress test with one slow hart and other fast harts
- `make verilate` : compile RTL/testbench with Verilator
- `make synth` : synthesize the cluster to generic gates with Yosys (see below)
- `make synth-ulx3s` / `make pnr-ulx3s` / `make bit-ulx3s` : synthesize, place & route and pack a bitstream of the cluster for the ULX3S FPGA board (see below)
- `make run MAXCYCLES=5000000` : run with a custom cycle limit
- `make APP=scratchpad-demo run STACK_SIZE=8192` : run with an 8 KiB per-core stack
- `make APP=stack-overflow-test run` : overflow hart 1's stack into the guard gap (expected to stop with `UNMAPPED WRITE ACCESS`)
- `make clean` : remove build artifacts

## Gate-level synthesis

`make synth` synthesizes `tb_top_verilator` (the whole cluster, including the
memory model) with Yosys into a technology-independent netlist of Yosys'
internal gate cells (`$_AND_`, `$_MUX_`, `$_DFF_*`, ...). No cell library is
involved. Requirements:

- Yosys in `PATH`
- [sv2v](https://github.com/zachjs/sv2v) in `PATH` (or `make synth SV2V=/path/to/sv2v`); the SystemVerilog sources are converted to Verilog first because Yosys' own frontend cannot parse them

The flow defines `SYNTHESIS`, which compiles out the simulation-only parts of
the testbench (firmware loading, plusargs, prints, the unmapped-access check). The
icache parameters work as for `make verilate`, e.g. `make synth ICACHE=0`.

Inferred memories (shared RAM, scratchpads, icache data and tag arrays) are
kept as generic `$mem_v2` cells instead of being expanded into flip-flops; see
`synth/generic.ys`. Yosys only infers a memory from an array that is not
accessed from a process with asynchronous reset, so keep such arrays in their
own `always_ff @(posedge clk_i)` block.

Outputs in `build/synth/`:

- `tb_top_verilator.gates.v` : gate-level netlist
- `tb_top_verilator.stat.txt` : cell counts per module
- `yosys.log` : Yosys log

## ULX3S FPGA flow

`make synth-ulx3s` synthesizes the cluster for the
[ULX3S](https://radiona.org/ulx3s/) board (Lattice ECP5) with Yosys'
`synth_ecp5`. `make pnr-ulx3s` then places and routes it with nextpnr-ecp5 (using `router2`), and
`make bit-ulx3s` inserts the firmware and packs a bitstream with ecppack. Requirements:

- Yosys and sv2v as for `make synth`
- `nextpnr-ecp5` for `pnr-ulx3s`; `ecpbram` and `ecppack` (Project Trellis) and Python 3 for `bit-ulx3s`

The top level is `synth/ulx3s/ulx3s_top.sv`, with the pin constraints in
`synth/ulx3s/ulx3s.lpf`. It runs the cluster from the 25 MHz oscillator; the
PWR button (`btn[0]`) resets it, and the LEDs show exit seen (0), exit code 0
(1), exit code not 0 (2) and a heartbeat (7).

The firmware `sw/$(ULX3S_APP).c` (default `hello-world`) is built and
preloaded into the shared RAM's block RAM, so the cores start running it after
configuration and after each reset. Synthesis fills the RAM with a random
placeholder (`ram_placeholder.hex`), and `make bit-ulx3s` replaces it in the
routed design with the firmware using `ecpbram`. Changing the firmware, e.g.
`make bit-ulx3s ULX3S_APP=reduction-demo`, therefore only reruns this step,
which takes seconds, not synthesis and place & route.

Characters written to the print register go out on the FTDI USB serial port
(`ftdi_rxd`, 115200 8N1 by default): the character output device
`tb/tb_char_out.sv` has a UART transmitter with a 16-byte FIFO that the ULX3S
top enables (`UART_ENABLE`); cores that print while the FIFO is full stall
until there is room. In simulation the UART is off and characters only go to
stdout. To watch the output, e.g.:

```sh
openFPGALoader -b ulx3s build/ulx3s/ulx3s_top.bit
screen /dev/ttyUSB0 115200     # Ctrl-A K Y to quit
```

Press PWR to run the firmware again. The startup code does not rely on what a
previous run left in RAM: hart 0 copies the initialized data from its load
image (placed after `.bss` by `bsp/link.ld`) and clears `.bss` at every boot,
and the other harts wait for it on the event unit, which the reset clears.

Differences from the simulated cluster:

- The memories are shrunk to fit into block RAM: 128 KiB shared RAM and 16 KiB
  per scratchpad by default. The address map stays the same; the scratchpad
  stride is unchanged, so the unmapped part of each window just gets larger.
- The CV32E40P clock gate is replaced by a pass-through
  (`synth/ulx3s/cv32e40p_fpga_clock_gate.sv`).
- The CV32E40P flip-flop register file is replaced by one in distributed RAM
  (`synth/ulx3s/cv32e40p_fpga_register_file.sv`), which saves about 3.5k LUTs
  per core. It reads as 0 after reset like the original; FP registers
  (`FPU=1`, `ZFINX=0`) are not supported.
- The firmware is part of the bitstream instead of being loaded with
  `+firmware=`; it must fit into the shrunk RAM, and the stack
  (`STACK_SIZE`) into the shrunk scratchpad.

Variables:

| Variable | Default | Meaning |
| --- | --- | --- |
| `ULX3S_DEVICE` | `85k` | ECP5 size (`12k`, `25k`, `45k`, `85k`) |
| `ULX3S_FREQ` | `25` | Target clock frequency in MHz for nextpnr |
| `ULX3S_RAM_ADDR_WIDTH` | `17` | log2 of the shared RAM size in bytes |
| `ULX3S_SPM_ADDR_WIDTH` | `14` | log2 of each scratchpad's size in bytes |
| `ULX3S_APP` | `hello-world` | Firmware (`sw/<app>.c`) preloaded into the shared RAM; empty for none |
| `ULX3S_BAUD` | `115200` | UART baud rate of the print output |
| `ULX3S_NEXTPNR_FLAGS` | | Extra nextpnr-ecp5 arguments, e.g. `--seed 2` |

Outputs in `build/ulx3s/`:

- `ulx3s_top.json` : synthesized netlist; `ulx3s_top.stat.txt` : cell counts; `yosys.log`
- `ulx3s_top.config` : placed and routed design; `nextpnr.log`, `nextpnr.report.json` : utilization and timing
- `ram_image.hex` : firmware image for the shared RAM; `ulx3s_top.fw.config` : routed design with the firmware
- `ulx3s_top.bit` : bitstream (`make bit-ulx3s`), e.g. for `openFPGALoader -b ulx3s`

## Optional waveform dump

Enable VCD tracing by passing `VERI_TRACE=--trace` and enabling `VCD_TRACE` in C++ compile flags, for example:

```sh
make clean
make run VERI_TRACE=--trace VERI_CFLAGS="-O2 -DVCD_TRACE"
```

The waveform file is written to `build/verilator/waves.vcd`.
