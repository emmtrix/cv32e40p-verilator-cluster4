# SPDX-FileCopyrightText: 2024 emmtrix Technologies GmbH
# SPDX-License-Identifier: Apache-2.0

ROOT_DIR := $(abspath .)
CV32E40P_DIR ?= cv32e40p
RTL_DIR := $(abspath $(CV32E40P_DIR)/rtl)
MANIFEST := $(CV32E40P_DIR)/cv32e40p_manifest.flist

TOOLCHAIN_ROOT ?= /opt/corev
RISCV_PREFIX ?= riscv32-corev-elf-
CROSS := $(TOOLCHAIN_ROOT)/bin/$(RISCV_PREFIX)
CC := $(CROSS)gcc
AR := $(CROSS)ar
OBJCOPY := $(CROSS)objcopy
OBJDUMP := $(CROSS)objdump
READELF := $(CROSS)readelf

VERILATOR ?= verilator

RISCV_ARCH ?= rv32imc_zicsr_zifencei
RISCV_ABI ?= ilp32
CFLAGS := -Os -g -Wall -pedantic -mabi=$(RISCV_ABI) -march=$(RISCV_ARCH)

BUILD_DIR := build
FW_BUILD_DIR := $(BUILD_DIR)/fw
VERI_BUILD_DIR := $(BUILD_DIR)/verilator
VERI_OBJ_DIR := $(VERI_BUILD_DIR)/obj_dir

APP ?= shared-memory-demo

# Per-core stack size in bytes. The stack sits at the start of each core's
# scratchpad; the rest of the scratchpad starts at SPM_DATA_ADDR(core).
STACK_SIZE ?= 16384
FW_ELF := $(FW_BUILD_DIR)/$(APP).elf
FW_HEX := $(FW_BUILD_DIR)/$(APP).hex
FW_MAP := $(FW_BUILD_DIR)/$(APP).map

BSP_SRCS := bsp/crt0.S bsp/handlers.S bsp/vectors.S bsp/syscalls.c bsp/startup_sync.c
BSP_OBJS := $(addprefix $(FW_BUILD_DIR)/,$(notdir $(BSP_SRCS:.S=.o)))
BSP_OBJS := $(BSP_OBJS:.c=.o)
BSP_LIB := $(FW_BUILD_DIR)/libcv-verif.a

APP_SRC := sw/$(APP).c
APP_OBJ := $(FW_BUILD_DIR)/$(APP).o

# Rewritten only when STACK_SIZE changes, so dependents rebuild on change.
STACK_SIZE_STAMP := $(FW_BUILD_DIR)/stack_size.stamp

SV_TB_SRCS := \
	tb/tb_top_verilator.sv \
	tb/tb_mem_types_pkg.sv \
	tb/tb_core_dma_engine.sv \
	tb/tb_cv32e40p_cluster_wrapper.sv \
	tb/tb_cv32e40p_cluster_core.sv \
	tb/rr_arbiter.sv \
	tb/tb_req_slice.sv \
	tb/tb_event_unit.sv \
	tb/tb_char_out.sv \
	tb/tb_shared_latency_pipe.sv \
	tb/tb_icache.sv \
	tb/mm_ram.sv \
	tb/dp_ram.sv \
	tb/scratchpad_ram.sv

CPP_TB_SRC := $(abspath tb/tb_top_verilator.cpp)
SIM_EXE := $(VERI_OBJ_DIR)/Vtb_top_verilator

# Per-core instruction cache. ICACHE=0 removes the caches, so every fetch goes
# straight to the shared instruction port.
ICACHE ?= 1
ICACHE_SIZE ?= 4096
ICACHE_LINE ?= 16
ICACHE_WAYS ?= 2
ICACHE_PARAMS := -GICACHE_ENABLE=$(ICACHE) -GICACHE_SIZE_BYTES=$(ICACHE_SIZE) \
	-GICACHE_LINE_BYTES=$(ICACHE_LINE) -GICACHE_WAYS=$(ICACHE_WAYS)

# Rewritten only when the cache parameters change, so the model re-verilates.
VERI_PARAMS_STAMP := $(VERI_BUILD_DIR)/params.stamp

MAXCYCLES ?= 20000000
VERI_CFLAGS ?= -O2
VERI_TRACE ?=

.PHONY: all run firmware verilate synth synth-ulx3s pnr-ulx3s bit-ulx3s clean FORCE

all: run

run: verilate firmware
	$(SIM_EXE) +firmware=$(FW_HEX) +maxcycles=$(MAXCYCLES)

firmware: $(FW_HEX)

# Depends on the Makefile so that a change of the image format regenerates it.
$(FW_HEX): $(FW_ELF) Makefile
	$(OBJCOPY) -O verilog --verilog-data-width=4 $< $@
	$(READELF) -a $< > $(FW_BUILD_DIR)/$(APP).readelf
	$(OBJDUMP) -d -M no-aliases -M numeric -S $< > $(FW_BUILD_DIR)/$(APP).objdump

$(FW_ELF): $(APP_OBJ) $(BSP_LIB) bsp/link.ld $(STACK_SIZE_STAMP) | $(FW_BUILD_DIR)
	$(CC) $(CFLAGS) -nostartfiles -o $@ \
		$(APP_OBJ) -T bsp/link.ld -L$(FW_BUILD_DIR) -lcv-verif \
		-Wl,--defsym=__stack_size=$(STACK_SIZE) \
		-Wl,-Map,$(FW_MAP) -lc -lgcc

$(BSP_LIB): $(BSP_OBJS)
	$(AR) rcs $@ $^

$(FW_BUILD_DIR)/%.o: bsp/%.S | $(FW_BUILD_DIR)
	$(CC) $(CFLAGS) -c $< -o $@

$(FW_BUILD_DIR)/%.o: bsp/%.c sw/cluster_sync.h | $(FW_BUILD_DIR)
	$(CC) $(CFLAGS) -I sw -c $< -o $@

$(APP_OBJ): $(APP_SRC) sw/cluster_sync.h $(STACK_SIZE_STAMP) | $(FW_BUILD_DIR)
	$(CC) $(CFLAGS) -DCL_STACK_SIZE=$(STACK_SIZE) -I bsp -I sw -c $< -o $@

$(STACK_SIZE_STAMP): FORCE | $(FW_BUILD_DIR)
	@echo '$(STACK_SIZE)' | cmp -s - $@ || echo '$(STACK_SIZE)' > $@

verilate: $(SIM_EXE)

$(VERI_PARAMS_STAMP): FORCE | $(VERI_BUILD_DIR)
	@echo '$(ICACHE_PARAMS)' | cmp -s - $@ || echo '$(ICACHE_PARAMS)' > $@

$(SIM_EXE): $(SV_TB_SRCS) $(CPP_TB_SRC) $(MANIFEST) $(VERI_PARAMS_STAMP) | $(VERI_BUILD_DIR)
	DESIGN_RTL_DIR=$(RTL_DIR) $(VERILATOR) --cc --sv --exe \
		--top-module tb_top_verilator \
		--Wno-lint --Wno-UNOPTFLAT --Wno-MODDUP \
		--Wno-BLKANDNBLK --Wno-MULTIDRIVEN --Wno-COMBDLY \
		$(VERI_TRACE) \
		$(ICACHE_PARAMS) \
		-f $(MANIFEST) $(SV_TB_SRCS) $(CPP_TB_SRC) \
		--Mdir $(VERI_OBJ_DIR) \
		-CFLAGS "-std=gnu++14 $(VERI_CFLAGS)"
	$(MAKE) -C $(VERI_OBJ_DIR) -f Vtb_top_verilator.mk

# Generic gate-level synthesis with Yosys. sv2v first converts the
# SystemVerilog sources to Verilog because Yosys' own frontend cannot parse
# them; SYNTHESIS compiles out the simulation-only parts of the testbench.
SV2V ?= sv2v
YOSYS ?= yosys
SYNTH_TOP ?= tb_top_verilator
SYNTH_BUILD_DIR := $(BUILD_DIR)/synth
SYNTH_SCRIPT := synth/generic.ys
SYNTH_SV2V_OUT := $(SYNTH_BUILD_DIR)/$(SYNTH_TOP).sv2v.v
SYNTH_NETLIST := $(SYNTH_BUILD_DIR)/$(SYNTH_TOP).gates.v
SYNTH_STAT := $(SYNTH_BUILD_DIR)/$(SYNTH_TOP).stat.txt
SYNTH_LOG := $(SYNTH_BUILD_DIR)/yosys.log

# Core sources from the manifest, minus the simulation-only tracer package and
# tb wrapper. The behavioural clock gate stays in as a generic latch + AND.
SYNTH_RTL_SRCS := $(filter-out %/cv32e40p_tracer_pkg.sv %/cv32e40p_tb_wrapper.sv, \
	$(subst $${DESIGN_RTL_DIR},$(RTL_DIR),$(shell grep -E '^[^/+].*\.sv$$' $(MANIFEST))))
SYNTH_INCDIRS := $(RTL_DIR)/include $(RTL_DIR)/../bhv $(RTL_DIR)/../bhv/include

SYNTH_CHPARAMS := -chparam ICACHE_ENABLE $(ICACHE) -chparam ICACHE_SIZE_BYTES $(ICACHE_SIZE) \
	-chparam ICACHE_LINE_BYTES $(ICACHE_LINE) -chparam ICACHE_WAYS $(ICACHE_WAYS)

synth: $(SYNTH_NETLIST)

$(SYNTH_SV2V_OUT): $(SYNTH_RTL_SRCS) $(SV_TB_SRCS) $(MANIFEST) | $(SYNTH_BUILD_DIR)
	$(SV2V) --define=SYNTHESIS $(addprefix --incdir=,$(SYNTH_INCDIRS)) \
		--top=$(SYNTH_TOP) $(SYNTH_RTL_SRCS) $(SV_TB_SRCS) > $@

SYNTH_YOSYS_CMDS := \
	read_verilog -DSYNTHESIS $(SYNTH_SV2V_OUT); \
	hierarchy -check -top $(SYNTH_TOP) $(SYNTH_CHPARAMS); \
	script $(SYNTH_SCRIPT); \
	tee -o $(SYNTH_STAT) stat -top $(SYNTH_TOP); \
	write_verilog -noattr $(SYNTH_NETLIST)

$(SYNTH_NETLIST): $(SYNTH_SV2V_OUT) $(SYNTH_SCRIPT) $(VERI_PARAMS_STAMP)
	$(YOSYS) -q -l $(SYNTH_LOG) -p '$(SYNTH_YOSYS_CMDS)'

# Synthesis and place & route for the ULX3S board (Lattice ECP5) with Yosys and
# nextpnr-ecp5. The memories are shrunk to fit into block RAM, and the
# simulation clock gate is replaced by a pass-through. The icache settings
# (ICACHE, ICACHE_SIZE, ...) are the same as for simulation.
NEXTPNR_ECP5 ?= nextpnr-ecp5
ECPPACK ?= ecppack
ECPBRAM ?= ecpbram
PYTHON ?= python3
ULX3S_DEVICE ?= 85k
ULX3S_PACKAGE ?= CABGA381
ULX3S_FREQ ?= 25
ULX3S_RAM_ADDR_WIDTH ?= 17
ULX3S_SPM_ADDR_WIDTH ?= 14
ULX3S_BAUD ?= 115200
# Firmware preloaded into the shared RAM (sw/$(ULX3S_APP).c); empty for none.
# It is inserted into the routed design by ecpbram, so changing it only
# reruns bit-ulx3s, not synthesis and place & route.
ULX3S_APP ?= hello-world
ULX3S_NEXTPNR_FLAGS ?=
ULX3S_TOP := ulx3s_top
ULX3S_DIR := synth/ulx3s
ULX3S_BUILD_DIR := $(BUILD_DIR)/ulx3s
ULX3S_LPF := $(ULX3S_DIR)/ulx3s.lpf
ULX3S_SRCS := $(ULX3S_DIR)/$(ULX3S_TOP).sv $(ULX3S_DIR)/cv32e40p_fpga_clock_gate.sv \
	$(ULX3S_DIR)/cv32e40p_fpga_register_file.sv
ULX3S_RTL_SRCS := $(filter-out %/cv32e40p_sim_clock_gate.sv %/cv32e40p_register_file_ff.sv,$(SYNTH_RTL_SRCS))
ULX3S_SV2V_OUT := $(ULX3S_BUILD_DIR)/$(ULX3S_TOP).sv2v.v
ULX3S_JSON := $(ULX3S_BUILD_DIR)/$(ULX3S_TOP).json
ULX3S_STAT := $(ULX3S_BUILD_DIR)/$(ULX3S_TOP).stat.txt
ULX3S_SYNTH_LOG := $(ULX3S_BUILD_DIR)/yosys.log
ULX3S_CONFIG := $(ULX3S_BUILD_DIR)/$(ULX3S_TOP).config
ULX3S_PNR_LOG := $(ULX3S_BUILD_DIR)/nextpnr.log
ULX3S_PNR_REPORT := $(ULX3S_BUILD_DIR)/nextpnr.report.json
ULX3S_BIT := $(ULX3S_BUILD_DIR)/$(ULX3S_TOP).bit
ULX3S_RAM_WORDS := $(shell echo $$(( (1 << $(ULX3S_RAM_ADDR_WIDTH)) / 4 )))
# Random content synthesized into the shared RAM; ecpbram finds it in the
# routed design and replaces it with the firmware image.
ULX3S_RAM_PLACEHOLDER := $(ULX3S_BUILD_DIR)/ram_placeholder.hex
ULX3S_RAM_IMAGE := $(ULX3S_BUILD_DIR)/ram_image.hex
ULX3S_FW_CONFIG := $(ULX3S_BUILD_DIR)/$(ULX3S_TOP).fw.config
ULX3S_APP_STAMP := $(ULX3S_BUILD_DIR)/app.stamp
ULX3S_PARAMS := RAM_ADDR_WIDTH=$(ULX3S_RAM_ADDR_WIDTH) SPM_ADDR_WIDTH=$(ULX3S_SPM_ADDR_WIDTH) \
	ICACHE_ENABLE=$(ICACHE) ICACHE_SIZE_BYTES=$(ICACHE_SIZE) \
	ICACHE_LINE_BYTES=$(ICACHE_LINE) ICACHE_WAYS=$(ICACHE_WAYS) UART_BAUD=$(ULX3S_BAUD)
ULX3S_FW_HEX := $(if $(ULX3S_APP),$(FW_BUILD_DIR)/$(ULX3S_APP).hex)
ULX3S_PARAMS_STAMP := $(ULX3S_BUILD_DIR)/params.stamp
ULX3S_PNR_STAMP := $(ULX3S_BUILD_DIR)/pnr.stamp

synth-ulx3s: $(ULX3S_JSON)

pnr-ulx3s: $(ULX3S_CONFIG)

bit-ulx3s: $(ULX3S_BIT)

$(ULX3S_PARAMS_STAMP): FORCE | $(ULX3S_BUILD_DIR)
	@echo '$(ULX3S_PARAMS)' | cmp -s - $@ || echo '$(ULX3S_PARAMS)' > $@

$(ULX3S_APP_STAMP): FORCE | $(ULX3S_BUILD_DIR)
	@echo '$(ULX3S_APP)' | cmp -s - $@ || echo '$(ULX3S_APP)' > $@

# The firmware for the FPGA image may be a different app than APP, so it is
# built by a sub-make; the hex only changes when the firmware does.
ifneq ($(ULX3S_FW_HEX),)
ifneq ($(ULX3S_APP),$(APP))
$(ULX3S_FW_HEX): FORCE
	$(MAKE) APP=$(ULX3S_APP) firmware
endif
endif

$(ULX3S_PNR_STAMP): FORCE | $(ULX3S_BUILD_DIR)
	@echo '$(ULX3S_DEVICE) $(ULX3S_PACKAGE) $(ULX3S_FREQ) $(ULX3S_NEXTPNR_FLAGS)' | cmp -s - $@ || \
		echo '$(ULX3S_DEVICE) $(ULX3S_PACKAGE) $(ULX3S_FREQ) $(ULX3S_NEXTPNR_FLAGS)' > $@

$(ULX3S_SV2V_OUT): $(ULX3S_RTL_SRCS) $(SV_TB_SRCS) $(ULX3S_SRCS) $(MANIFEST) | $(ULX3S_BUILD_DIR)
	$(SV2V) --define=SYNTHESIS $(addprefix --incdir=,$(SYNTH_INCDIRS)) \
		--top=$(ULX3S_TOP) $(ULX3S_RTL_SRCS) $(SV_TB_SRCS) $(ULX3S_SRCS) > $@

ULX3S_YOSYS_CMDS := \
	read_verilog -DSYNTHESIS $(ULX3S_SV2V_OUT); \
	chparam -set RAM_INIT_FILE "$(ULX3S_RAM_PLACEHOLDER)" $(ULX3S_TOP); \
	hierarchy -check -top $(ULX3S_TOP) $(subst =, ,$(addprefix -chparam=,$(ULX3S_PARAMS))); \
	synth_ecp5 -abc9 -top $(ULX3S_TOP) -json $(ULX3S_JSON); \
	tee -o $(ULX3S_STAT) stat -top $(ULX3S_TOP)

$(ULX3S_RAM_PLACEHOLDER): $(ULX3S_PARAMS_STAMP)
	$(ECPBRAM) -g $@ -w 32 -d $(ULX3S_RAM_WORDS) -s 1

$(ULX3S_JSON): $(ULX3S_SV2V_OUT) $(ULX3S_PARAMS_STAMP) $(ULX3S_RAM_PLACEHOLDER)
	$(YOSYS) -q -l $(ULX3S_SYNTH_LOG) -p '$(ULX3S_YOSYS_CMDS)'

$(ULX3S_CONFIG): $(ULX3S_JSON) $(ULX3S_LPF) $(ULX3S_PNR_STAMP)
	$(NEXTPNR_ECP5) --$(ULX3S_DEVICE) --package $(ULX3S_PACKAGE) \
		--freq $(ULX3S_FREQ) --router router2 \
		--json $(ULX3S_JSON) --lpf $(ULX3S_LPF) \
		--textcfg $@ --report $(ULX3S_PNR_REPORT) --log $(ULX3S_PNR_LOG) \
		$(ULX3S_NEXTPNR_FLAGS)

$(ULX3S_RAM_IMAGE): $(ULX3S_FW_HEX) $(ULX3S_APP_STAMP) $(ULX3S_PARAMS_STAMP) $(ULX3S_DIR)/ram_image.py
	$(PYTHON) $(ULX3S_DIR)/ram_image.py --words $(ULX3S_RAM_WORDS) \
		$(if $(ULX3S_FW_HEX),--firmware $(ULX3S_FW_HEX)) $@

$(ULX3S_FW_CONFIG): $(ULX3S_CONFIG) $(ULX3S_RAM_PLACEHOLDER) $(ULX3S_RAM_IMAGE)
	$(ECPBRAM) -i $(ULX3S_CONFIG) -o $@ -f $(ULX3S_RAM_PLACEHOLDER) -t $(ULX3S_RAM_IMAGE)

$(ULX3S_BIT): $(ULX3S_FW_CONFIG)
	$(ECPPACK) --compress $< $@

$(ULX3S_BUILD_DIR):
	mkdir -p $(ULX3S_BUILD_DIR)

$(FW_BUILD_DIR):
	mkdir -p $(FW_BUILD_DIR)

$(VERI_BUILD_DIR):
	mkdir -p $(VERI_BUILD_DIR)

$(SYNTH_BUILD_DIR):
	mkdir -p $(SYNTH_BUILD_DIR)

clean:
	rm -rf $(BUILD_DIR)
