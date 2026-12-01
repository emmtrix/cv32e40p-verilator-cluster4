// SPDX-FileCopyrightText: 2026 emmtrix Technologies GmbH
// SPDX-License-Identifier: Apache-2.0

// Per-core instruction cache.
//
// Sits between a core's OBI instruction port and the shared instruction
// fetch arbiter. Read-only, set-associative, true-LRU replacement.
//
// The tag and data arrays are read synchronously, so they map to block RAM:
// a request is granted first, the arrays are read at that clock edge, and
// the tags are compared in the following (lookup) cycle.
//
// Hit:  gnt in the request cycle, rvalid one cycle later (same timing as an
//       uncontended single-cycle memory). The next request can be granted
//       in the lookup cycle of a hit, so a core running from the cache
//       fetches one word per cycle without touching the shared port.
// Miss: the lookup cycle grants nothing; the whole line is fetched word by
//       word through mem_req_o (in address order, pipelined) and written
//       into the victim way as it arrives. The requested word is returned
//       right after the last word of the line.
//
// flush_i invalidates every line. It is driven by fence.i, so code written
// through the data port (stores or DMA) becomes visible to this core after a
// fence.i. A request granted in the same cycle as the flush (the core
// refetches pc+4 right away) is looked up after the invalidation and misses.
// A flush during a refill discards the line being fetched, because some of
// its words may have been read before the flush, and fetches it again.
//
// Responses are returned in order: at most one request is in flight.

module tb_icache #(
    parameter bit          ENABLE     = 1'b1,
    parameter int unsigned SIZE_BYTES = 4096,
    parameter int unsigned LINE_BYTES = 16,
    parameter int unsigned WAYS       = 2,
    parameter int unsigned CORE_ID    = 0
) (
    input  logic clk_i,
    input  logic rst_ni,
    input  logic flush_i,

    // Core side (instruction port, read only).
    input  tb_mem_types_pkg::tb_mem_req_t core_req_i,
    output tb_mem_types_pkg::tb_mem_rsp_t core_rsp_o,

    // Memory side (towards the shared instruction arbiter).
    output tb_mem_types_pkg::tb_mem_req_t mem_req_o,
    input  tb_mem_types_pkg::tb_mem_rsp_t mem_rsp_i
);

    generate
        if (!ENABLE) begin : gen_bypass
            assign mem_req_o  = core_req_i;
            assign core_rsp_o = mem_rsp_i;
        end else begin : gen_cache
            localparam int unsigned LINE_WORDS = LINE_BYTES / 4;
            localparam int unsigned SETS       = SIZE_BYTES / (LINE_BYTES * WAYS);
            localparam int unsigned OFFSET_W   = $clog2(LINE_BYTES);
            localparam int unsigned WORD_W     = (LINE_WORDS > 1) ? $clog2(LINE_WORDS) : 1;
            localparam int unsigned SET_W      = (SETS > 1) ? $clog2(SETS) : 1;
            localparam int unsigned INDEX_W    = (SETS > 1) ? $clog2(SETS) : 0;
            localparam int unsigned TAG_W      = 32 - OFFSET_W - INDEX_W;
            localparam int unsigned WAY_W      = (WAYS > 1) ? $clog2(WAYS) : 1;
            localparam int unsigned CNT_W      = $clog2(LINE_WORDS + 1);

`ifndef SYNTHESIS
            initial begin : checks
                if (LINE_BYTES < 4 || (LINE_BYTES & (LINE_BYTES - 1)) != 0)
                    $fatal(1, "[ICACHE] LINE_BYTES must be a power of two >= 4");
                if (WAYS < 1)
                    $fatal(1, "[ICACHE] WAYS must be >= 1");
                if (SETS < 1 || (SETS & (SETS - 1)) != 0 || SETS * WAYS * LINE_BYTES != SIZE_BYTES)
                    $fatal(1, "[ICACHE] SIZE_BYTES / (LINE_BYTES * WAYS) must be a power of two");
            end
`endif

            localparam int unsigned DATA_WORDS = SETS * LINE_WORDS;
            localparam int unsigned DADDR_W    = (DATA_WORDS > 1) ? $clog2(DATA_WORDS) : 1;

            typedef enum logic { S_IDLE, S_REFILL } state_e;

            logic [SETS-1:0][WAYS-1:0]            valid_q;
            // LRU age per way: 0 = most recently used, WAYS-1 = victim.
            logic [SETS-1:0][WAYS-1:0][WAY_W-1:0] age_q;

            state_e            state_q;

            // Request address fields (array read address).
            logic [SET_W-1:0]  req_set;
            logic [WORD_W-1:0] req_word;
            logic              core_gnt;

            // Lookup stage: the request granted in the previous cycle.
            logic              look_valid_q;
            logic [31:0]       look_addr_q;
            logic [SET_W-1:0]  look_set;
            logic [TAG_W-1:0]  look_tag;
            logic [WORD_W-1:0] look_word;
            logic [WAYS-1:0][31:0]      way_rdata;
            logic [WAYS-1:0][TAG_W-1:0] way_tag;
            logic              look_hit;
            logic              look_miss;
            logic [WAY_W-1:0]  hit_way;

            // Refill
            logic [31:0]       fill_base_q;
            logic [WORD_W-1:0] fill_word_sel_q;   // word the core asked for
            logic [WAY_W-1:0]  fill_way_q;
            logic [CNT_W-1:0]  issue_cnt_q;
            logic [CNT_W-1:0]  recv_cnt_q;
            logic              fill_discard_q;
            logic [31:0]       fill_rdata_q;
            logic              fill_rvalid_q;
            logic [SET_W-1:0]  fill_set;
            logic [TAG_W-1:0]  fill_tag;
            logic              fill_we;
            logic              fill_done;
            logic              install;
            logic [WAY_W-1:0]  victim_way;

            logic              touch_en;
            logic [SET_W-1:0]  touch_set;
            logic [WAY_W-1:0]  touch_way;
            logic              touch_en_q;
            logic [SET_W-1:0]  touch_set_q;
            logic [WAY_W-1:0]  touch_way_q;
            logic [WAY_W-1:0]  touch_age;
            logic [SETS-1:0]   touch_dec;
            logic [WAY_W-1:0]  lru_way;
            logic [WAY_W-1:0]  next_lru_way;
            logic              valid_clr;
            logic              valid_set;

            longint unsigned   stat_hits_q;
            longint unsigned   stat_misses_q;
            longint unsigned   stat_flushes_q;
            longint unsigned   stat_refill_flushes_q;

            assign req_set   = (INDEX_W > 0) ? SET_W'(core_req_i.addr >> OFFSET_W) : '0;
            assign req_word  = (LINE_WORDS > 1) ? WORD_W'(core_req_i.addr >> 2) : '0;

            assign look_set  = (INDEX_W > 0) ? SET_W'(look_addr_q >> OFFSET_W) : '0;
            assign look_tag  = TAG_W'(look_addr_q >> (OFFSET_W + INDEX_W));
            assign look_word = (LINE_WORDS > 1) ? WORD_W'(look_addr_q >> 2) : '0;

            assign fill_set  = (INDEX_W > 0) ? SET_W'(fill_base_q >> OFFSET_W) : '0;
            assign fill_tag  = TAG_W'(fill_base_q >> (OFFSET_W + INDEX_W));

            // Tag and data arrays, one pair per way. They are neither reset
            // nor accessed from another process, so synthesis keeps them as
            // memories. They are only written during a refill, when nothing
            // is looked up, so read-during-write behaviour does not matter.
            for (genvar w = 0; w < WAYS; w++) begin : gen_way
                (* no_rw_check *)
                logic [31:0]      data_mem [DATA_WORDS];
                (* no_rw_check *)
                logic [TAG_W-1:0] tag_mem  [SETS];
                logic [31:0]      data_rd_q;
                logic [TAG_W-1:0] tag_rd_q;

                always_ff @(posedge clk_i) begin
                    if (fill_we && fill_way_q == WAY_W'(w))
                        data_mem[DADDR_W'(int'(fill_set) * LINE_WORDS + int'(recv_cnt_q[WORD_W-1:0]))] <= mem_rsp_i.rdata;
                    data_rd_q <= data_mem[DADDR_W'(int'(req_set) * LINE_WORDS + int'(req_word))];
                end

                always_ff @(posedge clk_i) begin
                    if (install && fill_way_q == WAY_W'(w))
                        tag_mem[fill_set] <= fill_tag;
                    tag_rd_q <= tag_mem[req_set];
                end

                assign way_rdata[w] = data_rd_q;
                assign way_tag[w]   = tag_rd_q;
            end

            always_comb begin
                look_hit = 1'b0;
                hit_way  = '0;
                for (int w = 0; w < WAYS; w++) begin
                    if (!look_hit && valid_q[look_set][w] && way_tag[w] == look_tag) begin
                        look_hit = 1'b1;
                        hit_way  = WAY_W'(w);
                    end
                end
                look_hit = look_valid_q && look_hit;
            end

            assign look_miss = look_valid_q && !look_hit;

            // Victim: first invalid way, otherwise the least recently used
            // one. The LRU update of the previous cycle is still pending in
            // touch_*_q; if it makes the LRU way of this set the most recently
            // used one, the next-oldest way becomes the victim.
            always_comb begin
                logic found;
                lru_way      = '0;
                next_lru_way = '0;
                for (int w = 0; w < WAYS; w++) begin
                    if (age_q[look_set][w] == WAY_W'(WAYS - 1))
                        lru_way = WAY_W'(w);
                    if (WAYS > 1 && age_q[look_set][w] == WAY_W'(WAYS - 2))
                        next_lru_way = WAY_W'(w);
                end

                found      = 1'b0;
                victim_way = '0;
                for (int w = 0; w < WAYS; w++) begin
                    if (!found && !valid_q[look_set][w]) begin
                        found      = 1'b1;
                        victim_way = WAY_W'(w);
                    end
                end
                if (!found) begin
                    if (WAYS > 1 && touch_en_q && touch_set_q == look_set && touch_way_q == lru_way)
                        victim_way = next_lru_way;
                    else
                        victim_way = lru_way;
                end
            end

            assign core_gnt = core_req_i.req && (state_q == S_IDLE) && !look_miss;

            assign core_rsp_o.gnt    = core_gnt;
            assign core_rsp_o.rvalid = look_hit || fill_rvalid_q;
            assign core_rsp_o.rdata  = fill_rvalid_q ? fill_rdata_q : way_rdata[hit_way];

            assign mem_req_o.req   = (state_q == S_REFILL) && (issue_cnt_q < CNT_W'(LINE_WORDS));
            assign mem_req_o.addr  = fill_base_q + {issue_cnt_q, 2'b00};
            assign mem_req_o.we    = 1'b0;
            assign mem_req_o.be    = 4'b1111;
            assign mem_req_o.wdata = '0;

            assign fill_we   = (state_q == S_REFILL) && mem_rsp_i.rvalid;
            assign fill_done = fill_we && (recv_cnt_q == CNT_W'(LINE_WORDS - 1));
            assign install   = fill_done && !fill_discard_q && !flush_i;

            // Valid bits: the victim's bit is cleared while the refill
            // overwrites its data (nothing is looked up meanwhile), an install
            // sets it, and a flush clears all of them, winning over a
            // same-cycle install. All per-line updates go to fill_set, so the
            // set is decoded once (fill_dec) for them and once (look_dec) for
            // the LRU update on a hit.
            assign valid_clr = (state_q == S_REFILL) && !install;
            assign valid_set = install;

            logic [SETS-1:0] fill_dec;

            always_comb begin
                for (int s = 0; s < SETS; s++) begin
                    fill_dec[s]  = (SET_W'(s) == fill_set);
                    touch_dec[s] = (SET_W'(s) == touch_set_q);
                end
            end

            always_ff @(posedge clk_i or negedge rst_ni) begin
                if (!rst_ni) begin
                    valid_q <= '0;
                end else if (flush_i) begin
                    valid_q <= '0;
                end else begin
                    for (int s = 0; s < SETS; s++) begin
                        for (int w = 0; w < WAYS; w++) begin
                            if (fill_dec[s] && WAY_W'(w) == fill_way_q) begin
                                if (valid_clr) valid_q[s][w] <= 1'b0;
                                if (valid_set) valid_q[s][w] <= 1'b1;
                            end
                        end
                    end
                end
            end

            // LRU update: a hit or an installed line becomes most recently used.
            // Hits happen only in S_IDLE and installs only in S_REFILL, so at
            // most one of them touches the LRU state per cycle. The update is
            // registered and applied one cycle later, which keeps the tag
            // compare out of the age update logic; the victim selection above
            // accounts for the pending update.
            assign touch_en  = look_hit || install;
            assign touch_set = look_hit ? look_set : fill_set;
            assign touch_way = look_hit ? hit_way : fill_way_q;
            assign touch_age = age_q[touch_set_q][touch_way_q];

            always_ff @(posedge clk_i or negedge rst_ni) begin
                if (!rst_ni) begin
                    touch_en_q  <= 1'b0;
                    touch_set_q <= '0;
                    touch_way_q <= '0;
                end else begin
                    touch_en_q <= touch_en;
                    if (touch_en) begin
                        touch_set_q <= touch_set;
                        touch_way_q <= touch_way;
                    end
                end
            end

            always_ff @(posedge clk_i or negedge rst_ni) begin
                if (!rst_ni) begin
                    for (int s = 0; s < SETS; s++)
                        for (int w = 0; w < WAYS; w++)
                            age_q[s][w] <= WAY_W'(w);
                end else if (touch_en_q) begin
                    // Constant indices only: a variable-index write to the
                    // packed array would synthesize to wide shifters.
                    for (int s = 0; s < SETS; s++) begin
                        if (touch_dec[s]) begin
                            for (int w = 0; w < WAYS; w++) begin
                                if (WAY_W'(w) == touch_way_q)
                                    age_q[s][w] <= '0;
                                else if (age_q[s][w] < touch_age)
                                    age_q[s][w] <= age_q[s][w] + 1'b1;
                            end
                        end
                    end
                end
            end

            always_ff @(posedge clk_i or negedge rst_ni) begin
                if (!rst_ni) begin
                    state_q         <= S_IDLE;
                    look_valid_q    <= 1'b0;
                    look_addr_q     <= '0;
                    fill_base_q     <= '0;
                    fill_word_sel_q <= '0;
                    fill_way_q      <= '0;
                    issue_cnt_q     <= '0;
                    recv_cnt_q      <= '0;
                    fill_discard_q  <= 1'b0;
                    fill_rdata_q    <= '0;
                    fill_rvalid_q   <= 1'b0;
                    stat_hits_q     <= '0;
                    stat_misses_q   <= '0;
                    stat_flushes_q  <= '0;
                    stat_refill_flushes_q <= '0;
                end else begin
                    look_valid_q  <= core_gnt;
                    fill_rvalid_q <= 1'b0;
                    if (core_gnt)
                        look_addr_q <= core_req_i.addr;
                    if (look_hit)
                        stat_hits_q <= stat_hits_q + 1;

                    unique case (state_q)
                        S_IDLE: begin
                            if (look_miss) begin
                                state_q         <= S_REFILL;
                                fill_base_q     <= {look_addr_q[31:OFFSET_W], OFFSET_W'(0)};
                                fill_word_sel_q <= look_word;
                                fill_way_q      <= victim_way;
                                issue_cnt_q     <= '0;
                                recv_cnt_q      <= '0;
                                fill_discard_q  <= 1'b0;
                                stat_misses_q   <= stat_misses_q + 1;
                            end
                        end
                        S_REFILL: begin
                            if (mem_req_o.req && mem_rsp_i.gnt)
                                issue_cnt_q <= issue_cnt_q + 1'b1;
                            if (fill_we) begin
                                if (recv_cnt_q[WORD_W-1:0] == fill_word_sel_q)
                                    fill_rdata_q <= mem_rsp_i.rdata;
                                recv_cnt_q <= recv_cnt_q + 1'b1;
                            end
                            if (flush_i) begin
                                fill_discard_q        <= 1'b1;
                                stat_refill_flushes_q <= stat_refill_flushes_q + 1;
                            end
                            if (fill_done) begin
                                if (install) begin
                                    state_q       <= S_IDLE;
                                    fill_rvalid_q <= 1'b1;
                                end else begin
                                    // Discarded: fetch the line again.
                                    issue_cnt_q    <= '0;
                                    recv_cnt_q     <= '0;
                                    fill_discard_q <= 1'b0;
                                end
                            end
                        end
                        default: state_q <= S_IDLE;
                    endcase

                    if (flush_i)
                        stat_flushes_q <= stat_flushes_q + 1;
                end
            end

`ifndef SYNTHESIS
            final begin
                $display("[ICACHE] core %0d: hits=%0d misses=%0d flushes=%0d flushes_during_refill=%0d",
                         CORE_ID, stat_hits_q, stat_misses_q, stat_flushes_q, stat_refill_flushes_q);
            end
`endif
        end
    endgenerate

endmodule
