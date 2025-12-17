// Fully Associative L1 D-Cache with LRU Replacement
// Part (c) EXTRA CREDIT: Same cache as part (b), but with LRU instead of Random
//
// IMPORTANT: This has the SAME organization as l1_cache_fully_assoc_random.v
// ONLY DIFFERENCE: Replacement policy (Random → LRU)
//
// Configuration: 8 KB cache, 128 lines (fully associative), 64-byte lines
// Address: TAG (26 bits) | OFFSET (6 bits) - NO INDEX!

`include "alu_gates_64.v"
`include "addr_alu.v"
`include "regs_and_counters.v"

module l1_cache_fully_assoc_lru #(
  parameter ADDR_W=32,
  parameter LINE_BYTES=64,
  parameter LINE_BITS=512,
  parameter L1_BYTES=8192,
  parameter LINES=128,
  parameter BUS_BYTES=8
)(
  input  wire                 clk, 
  input  wire                 rst,
  input  wire                 cpu_req_valid,
  input  wire                 cpu_req_write,
  input  wire [ADDR_W-1:0]    cpu_req_addr,
  input  wire [31:0]          cpu_req_wdata,
  output reg                  cpu_req_ready,
  output reg                  cpu_resp_valid,
  output reg  [31:0]          cpu_resp_rdata,
  input  wire                 stat_clear,
  input  wire                 invalidate,
  output wire [31:0]          stat_accesses,
  output wire [31:0]          stat_misses,
  output wire [31:0]          stat_mem_txns,
  output wire [31:0]          stat_beats,
  output wire [63:0]          stat_bytes
);

  // ============================================================================
  // ADDRESS FIELDS - FULLY ASSOCIATIVE
  // ============================================================================
  localparam OFFSET_BITS = 6;
  localparam TAG_BITS = ADDR_W - OFFSET_BITS;  // 26 bits

  // ============================================================================
  // CACHE STORAGE
  // ============================================================================
  reg                    valid [0:LINES-1];
  reg                    dirty [0:LINES-1];
  reg [TAG_BITS-1:0]     tags  [0:LINES-1];
  reg [LINE_BITS-1:0]    data  [0:LINES-1];
  
  // ============================================================================
  // LRU TRACKING FOR FULLY ASSOCIATIVE CACHE
  // ============================================================================
  // For 128 lines, we use a simple counter-based approach:
  // Each line has an "age" counter. On every access:
  // - Accessed line's age = 0 (most recently used)
  // - All other lines' ages increment (if not max)
  // - LRU victim = line with maximum age
  //
  // This requires 7 bits per line (0-127)
  // Total: 128 lines × 7 bits = 896 bits for LRU tracking
  //
  // Alternative: True LRU matrix would need 128×128 bits = 16KB!
  // This pseudo-LRU is more practical.
  
  reg [6:0] lru_age [0:LINES-1];  // Age counter per line (0=MRU, 127=LRU)

  integer ii;

  // ============================================================================
  // REQUEST LATCHING
  // ============================================================================
  reg                  rq_write;
  reg [ADDR_W-1:0]     rq_addr;
  reg [31:0]           rq_wdata;
  reg [TAG_BITS-1:0]   rq_tag;
  reg [OFFSET_BITS-1:0] rq_off;

  wire [3:0] word_sel = rq_off[5:2];

  // ============================================================================
  // HIT/MISS DETECTION
  // ============================================================================
  wire [LINES-1:0] line_hit;
  wire             any_hit;
  wire [6:0]       hit_line;

  genvar w;
  generate
    for (w = 0; w < LINES; w = w + 1) begin: HIT_DETECT
      wire tag_match = (tags[w] == rq_tag);
      assign line_hit[w] = valid[w] && tag_match;
    end
  endgenerate

  assign any_hit = |line_hit;

  function [6:0] find_hit_line;
    input [LINES-1:0] hits;
    integer i;
    begin
      find_hit_line = 7'd0;
      for (i = 0; i < LINES; i = i + 1) begin
        if (hits[i]) begin
          find_hit_line = i[6:0];
        end
      end
    end
  endfunction
  
  assign hit_line = find_hit_line(line_hit);

  // ============================================================================
  // LRU VICTIM SELECTION
  // ============================================================================
  // Find the line with the highest age (least recently used)
  // If any line is invalid, prefer that first
  
  reg [6:0] victim_line;
  
  always @(*) begin
    victim_line = 7'd0;
    
    // First, check for any invalid lines
    for (ii = 0; ii < LINES; ii = ii + 1) begin
      if (!valid[ii]) begin
        victim_line = ii[6:0];
      end
    end
    
    // If all lines valid, find the one with maximum age (LRU)
    // We need to check if we found an invalid line above
    if (valid[victim_line]) begin
      // All lines are valid, find LRU
      for (ii = 1; ii < LINES; ii = ii + 1) begin
        if (lru_age[ii] > lru_age[victim_line]) begin
          victim_line = ii[6:0];
        end
      end
    end
  end

  // ============================================================================
  // LRU UPDATE LOGIC
  // ============================================================================
  // When a line is accessed (hit or fill), update LRU ages:
  // - Accessed line: age = 0 (most recently used)
  // - All other valid lines: age++ (up to max 127)
  //
  // This is a simplified LRU that works well in practice
  
  task update_lru;
    input [6:0] accessed_line;
    integer i;
    begin
      // Set accessed line to most recently used
      lru_age[accessed_line] = 7'd0;
      
      // Age all other valid lines
      for (i = 0; i < LINES; i = i + 1) begin
        if (i != accessed_line && valid[i]) begin
          // Increment age, but saturate at maximum
          if (lru_age[i] < 7'd127) begin
            lru_age[i] = lru_age[i] + 7'd1;
          end
        end
      end
    end
  endtask

  // ============================================================================
  // FSM STATES
  // ============================================================================
  typedef enum logic [2:0] {
    S_IDLE,
    S_LOOKUP,
    S_EVICT,
    S_FILL,
    S_RESP
  } state_t;
  
  state_t cstate;

  // ============================================================================
  // MEMORY TRANSFER CONTROL
  // ============================================================================
  reg  [2:0] beat;
  reg  [ADDR_W-1:0] cur_addr;
  reg  [2:0] mem_delay;
  
  wire [ADDR_W-1:0] line_base = {rq_addr[ADDR_W-1:OFFSET_BITS], {OFFSET_BITS{1'b0}}};
  wire [ADDR_W-1:0] cur_addr_plus8;
  add8 #(ADDR_W) ADD8(.a(cur_addr), .y(cur_addr_plus8));

  // ============================================================================
  // MEMORY MODEL
  // ============================================================================
  reg [7:0] memory [0:4*1024*1024-1];

  // ============================================================================
  // STATISTICS
  // ============================================================================
  reg stat_clear_q;
  always @(posedge clk) stat_clear_q <= stat_clear;
  
  wire acc_inc  = (cstate == S_IDLE) && cpu_req_valid && cpu_req_ready;
  wire miss_inc = (cstate == S_LOOKUP) && !any_hit;
  wire beat_inc = ((cstate == S_EVICT || cstate == S_FILL) && mem_delay == 0);
  
  counter_inc1 #(32) CACC (.clk(clk), .rst(rst), .clr(stat_clear_q), 
                           .inc(acc_inc),  .q(stat_accesses));
  counter_inc1 #(32) CMIS (.clk(clk), .rst(rst), .clr(stat_clear_q), 
                           .inc(miss_inc), .q(stat_misses));
  counter_inc1 #(32) CBEAT(.clk(clk), .rst(rst), .clr(stat_clear_q), 
                           .inc(beat_inc), .q(stat_beats));
  counter_inc8 #(64) CBYTE(.clk(clk), .rst(rst), .clr(stat_clear_q), 
                           .inc8(beat_inc), .q(stat_bytes));
  
  reg txn_inc;
  counter_inc1 #(32) CTXN (.clk(clk), .rst(rst), .clr(stat_clear_q), 
                           .inc(txn_inc), .q(stat_mem_txns));

  // ============================================================================
  // MAIN FSM
  // ============================================================================
  reg [6:0] active_line;

  always @(posedge clk) begin
    if (rst) begin
      cstate <= S_IDLE;
      cpu_req_ready <= 1'b1;
      cpu_resp_valid <= 1'b0;
      beat <= 0;
      mem_delay <= 0;
      txn_inc <= 0;
      active_line <= 0;
      
      // Initialize all lines
      for (ii = 0; ii < LINES; ii = ii + 1) begin
        valid[ii] <= 1'b0;
        dirty[ii] <= 1'b0;
        tags[ii] <= {TAG_BITS{1'b0}};
        data[ii] <= {LINE_BITS{1'b0}};
        lru_age[ii] <= 7'd0;  // Initialize LRU ages
      end
    end 
    else begin
      cpu_resp_valid <= 1'b0;
      txn_inc <= 0;
      
      if (invalidate) begin
        for (ii = 0; ii < LINES; ii = ii + 1) begin
          valid[ii] <= 1'b0;
          dirty[ii] <= 1'b0;
        end
      end

      case (cstate)
        S_IDLE: begin
          cpu_req_ready <= 1'b1;
          if (cpu_req_valid && cpu_req_ready) begin
            rq_write <= cpu_req_write;
            rq_addr  <= cpu_req_addr;
            rq_wdata <= cpu_req_wdata;
            rq_off   <= cpu_req_addr[OFFSET_BITS-1:0];
            rq_tag   <= cpu_req_addr[ADDR_W-1:OFFSET_BITS];
            
            cpu_req_ready <= 1'b0;
            cstate <= S_LOOKUP;
          end
        end
        
        S_LOOKUP: begin
          if (any_hit) begin
            // ==================== CACHE HIT ====================
            active_line <= hit_line;
            
            // UPDATE LRU: Mark this line as most recently used
            update_lru(hit_line);
            
            if (rq_write) begin
              data[hit_line][(word_sel*32) +: 32] <= rq_wdata;
              dirty[hit_line] <= 1'b1;
            end else begin
              cpu_resp_rdata <= data[hit_line][(word_sel*32) +: 32];
            end
            
            cpu_resp_valid <= 1'b1;
            cpu_req_ready <= 1'b1;
            cstate <= S_IDLE;
          end 
          else begin
            // ==================== CACHE MISS ====================
            active_line <= victim_line;
            
            if (valid[victim_line] && dirty[victim_line]) begin
              beat <= 0;
              mem_delay <= 3'd4;
              cur_addr <= {tags[victim_line], {OFFSET_BITS{1'b0}}};
              txn_inc <= 1;
              cstate <= S_EVICT;
            end 
            else begin
              beat <= 0;
              mem_delay <= 3'd4;
              cur_addr <= line_base;
              txn_inc <= 1;
              cstate <= S_FILL;
            end
          end
        end
        
        S_EVICT: begin
          if (mem_delay > 0) begin
            mem_delay <= mem_delay - 1;
          end 
          else begin
            memory[cur_addr + 0] <= data[active_line][(beat*64)    +: 8];
            memory[cur_addr + 1] <= data[active_line][(beat*64+8)  +: 8];
            memory[cur_addr + 2] <= data[active_line][(beat*64+16) +: 8];
            memory[cur_addr + 3] <= data[active_line][(beat*64+24) +: 8];
            memory[cur_addr + 4] <= data[active_line][(beat*64+32) +: 8];
            memory[cur_addr + 5] <= data[active_line][(beat*64+40) +: 8];
            memory[cur_addr + 6] <= data[active_line][(beat*64+48) +: 8];
            memory[cur_addr + 7] <= data[active_line][(beat*64+56) +: 8];
            
            if (beat == 7) begin
              dirty[active_line] <= 1'b0;
              beat <= 0;
              mem_delay <= 3'd4;
              cur_addr <= line_base;
              txn_inc <= 1;
              cstate <= S_FILL;
            end 
            else begin
              beat <= beat + 1;
              cur_addr <= cur_addr_plus8;
              mem_delay <= 3'd4;
            end
          end
        end
        
        S_FILL: begin
          if (mem_delay > 0) begin
            mem_delay <= mem_delay - 1;
          end 
          else begin
            data[active_line][(beat*64)    +: 8] <= memory[cur_addr + 0];
            data[active_line][(beat*64+8)  +: 8] <= memory[cur_addr + 1];
            data[active_line][(beat*64+16) +: 8] <= memory[cur_addr + 2];
            data[active_line][(beat*64+24) +: 8] <= memory[cur_addr + 3];
            data[active_line][(beat*64+32) +: 8] <= memory[cur_addr + 4];
            data[active_line][(beat*64+40) +: 8] <= memory[cur_addr + 5];
            data[active_line][(beat*64+48) +: 8] <= memory[cur_addr + 6];
            data[active_line][(beat*64+56) +: 8] <= memory[cur_addr + 7];
            
            if (beat == 7) begin
              valid[active_line] <= 1'b1;
              tags[active_line] <= rq_tag;
              
              // UPDATE LRU: Mark filled line as most recently used
              update_lru(active_line);
              
              cstate <= S_RESP;
            end 
            else begin
              beat <= beat + 1;
              cur_addr <= cur_addr_plus8;
              mem_delay <= 3'd4;
            end
          end
        end
        
        S_RESP: begin
          if (rq_write) begin
            data[active_line][(word_sel*32) +: 32] <= rq_wdata;
            dirty[active_line] <= 1'b1;
          end else begin
            cpu_resp_rdata <= data[active_line][(word_sel*32) +: 32];
          end
          
          cpu_resp_valid <= 1'b1;
          cpu_req_ready <= 1'b1;
          cstate <= S_IDLE;
        end
      endcase
    end
  end

endmodule