// Fully Associative L1 D-Cache with Random Replacement
// Configuration: 8 KB cache, 128 lines (no sets!), 64-byte lines
// Part (b) of Mini Project 2: Associative Cache with Random Replacement
//
// KEY DIFFERENCE from Set-Associative:
// - NO INDEX BITS in address (no sets to select)
// - ALL 128 lines are checked in parallel
// - Any address can map to ANY line
// - Address breakdown: TAG (26 bits) | OFFSET (6 bits)

`include "alu_gates_64.v"
`include "addr_alu.v"
`include "regs_and_counters.v"

module l1_cache_fully_assoc_random #(
  parameter ADDR_W=32,       // Address width
  parameter LINE_BYTES=64,   // Bytes per cache line
  parameter LINE_BITS=512,   // Bits per cache line (64 bytes × 8)
  parameter L1_BYTES=8192,   // Total cache size (8 KB)
  parameter LINES=128,       // Number of cache lines (fully associative!)
  parameter BUS_BYTES=8      // Bus transfer width (8 bytes per beat)
)(
  // Clock and reset
  input  wire                 clk, 
  input  wire                 rst,
  
  // CPU interface
  input  wire                 cpu_req_valid,
  input  wire                 cpu_req_write,
  input  wire [ADDR_W-1:0]    cpu_req_addr,
  input  wire [31:0]          cpu_req_wdata,
  output reg                  cpu_req_ready,
  output reg                  cpu_resp_valid,
  output reg  [31:0]          cpu_resp_rdata,

  // Control signals
  input  wire                 stat_clear,      // Clear statistics
  input  wire                 invalidate,      // Invalidate all cache lines

  // Statistics outputs
  output wire [31:0]          stat_accesses,   // Total cache accesses
  output wire [31:0]          stat_misses,     // Total cache misses
  output wire [31:0]          stat_mem_txns,   // Memory transactions (64B)
  output wire [31:0]          stat_beats,      // Memory beats (8B)
  output wire [63:0]          stat_bytes       // Total bytes transferred
);

  // ============================================================================
  // ADDRESS FIELD CALCULATIONS - FULLY ASSOCIATIVE
  // ============================================================================
  // For FULLY associative cache with 128 lines:
  // - NO INDEX BITS (no sets to select)
  // - Offset: 6 bits (64 bytes per line = 2^6)
  // - Tag: 26 bits (32 - 6 = 26 bits)
  //
  // This is the KEY DIFFERENCE from direct-mapped:
  // Direct-mapped: TAG | INDEX | OFFSET
  // Fully-assoc:   TAG | OFFSET  (no index!)
  
  localparam OFFSET_BITS = 6;   // log2(64)
  localparam TAG_BITS = ADDR_W - OFFSET_BITS;  // 26 bits (no index!)

  // ============================================================================
  // CACHE STORAGE ARRAYS
  // ============================================================================
  // Fully associative: 128 lines, each line can hold any address
  
  reg                    valid [0:LINES-1];  // Valid bit per line
  reg                    dirty [0:LINES-1];  // Dirty bit per line
  reg [TAG_BITS-1:0]     tags  [0:LINES-1];  // Tag per line (26 bits!)
  reg [LINE_BITS-1:0]    data  [0:LINES-1];  // Data per line

  integer ii;  // Loop variable for initialization

  // ============================================================================
  // REQUEST LATCHING
  // ============================================================================
  
  reg                  rq_write;
  reg [ADDR_W-1:0]     rq_addr;
  reg [31:0]           rq_wdata;
  reg [TAG_BITS-1:0]   rq_tag;        // Tag to compare (26 bits)
  reg [OFFSET_BITS-1:0] rq_off;       // Offset within line (6 bits)

  // Word select within cache line
  wire [3:0] word_sel = rq_off[5:2];

  // ============================================================================
  // HIT/MISS DETECTION - CHECK ALL 128 LINES
  // ============================================================================
  // This is the KEY characteristic of fully associative:
  // We must compare the tag against ALL 128 lines in parallel!
  //
  // In hardware, this requires 128 comparators running simultaneously.
  // This is why fully associative caches are expensive and typically small.
  
  wire [LINES-1:0] line_hit;     // Hit indicator for each line
  wire             any_hit;       // True if any line hits
  wire [6:0]       hit_line;      // Which line had the hit (0-127)

  // Generate hit detection for ALL 128 lines
  genvar w;
  generate
    for (w = 0; w < LINES; w = w + 1) begin: HIT_DETECT
      // Check if this line has valid data with matching tag
      wire tag_match = (tags[w] == rq_tag);
      assign line_hit[w] = valid[w] && tag_match;
    end
  endgenerate

  // Any hit if any line matches
  assign any_hit = |line_hit;  // OR reduction

  // Priority encoder to find which line hit
  // (Searches from line 0 to 127, returns first match)
  function [6:0] find_hit_line;
    input [LINES-1:0] hits;
    integer i;
    begin
      find_hit_line = 7'd0;
      for (i = 0; i < LINES; i = i + 1) begin
        if (hits[i]) begin
          find_hit_line = i[6:0];
          // Note: In real hardware, this would be a priority encoder circuit
          // We return the first (lowest numbered) matching line
        end
      end
    end
  endfunction
  
  assign hit_line = find_hit_line(line_hit);

  // ============================================================================
  // REPLACEMENT POLICY - RANDOM
  // ============================================================================
  // For fully associative cache, when all lines are full, we need to choose
  // which line to evict. We use simple pseudo-random replacement.
  //
  // In real processors, fully associative caches often use LRU or pseudo-LRU
  // because with so few lines, tracking LRU is feasible.
  
  reg [6:0] random_line;  // Random line selector (0-127, needs 7 bits)
  
  // Simple counter-based pseudo-random number generator
  always @(posedge clk) begin
    if (rst)
      random_line <= 7'd0;
    else
      random_line <= random_line + 7'd1;  // Cycles through 0-127
  end

  // ============================================================================
  // VICTIM SELECTION
  // ============================================================================
  // When we have a miss, choose which line to replace:
  // 1. If any line is invalid (empty), use that first
  // 2. Otherwise, use random replacement
  
  reg [6:0] victim_line;  // Which line to replace on miss
  
  // Find first invalid line, or use random if all valid
  always @(*) begin
    victim_line = random_line;  // Default to random
    
    // Search for first invalid line
    // (In hardware, this would be a priority encoder)
    for (ii = 0; ii < LINES; ii = ii + 1) begin
      if (!valid[ii]) begin
        victim_line = ii[6:0];
        // Note: This finds the FIRST invalid line
        // In synthesizable code, we'd use a proper priority encoder
      end
    end
  end

  // ============================================================================
  // FSM STATES
  // ============================================================================
  typedef enum logic [2:0] {
    S_IDLE,      // Ready for new request
    S_LOOKUP,    // Checking cache for hit/miss
    S_EVICT,     // Writing back dirty line to memory
    S_FILL,      // Loading new line from memory
    S_RESP       // Responding to CPU
  } state_t;
  
  state_t cstate;

  // ============================================================================
  // MEMORY TRANSFER CONTROL
  // ============================================================================
  
  reg  [2:0] beat;                      // Beat counter (0-7)
  reg  [ADDR_W-1:0] cur_addr;          // Current memory address
  reg  [2:0] mem_delay;                 // Cycles to wait per beat
  
  // Calculate base address of cache line (aligned to 64-byte boundary)
  wire [ADDR_W-1:0] line_base = {rq_addr[ADDR_W-1:OFFSET_BITS], {OFFSET_BITS{1'b0}}};
  
  // Address incrementer for next beat (+8 bytes)
  wire [ADDR_W-1:0] cur_addr_plus8;
  add8 #(ADDR_W) ADD8(.a(cur_addr), .y(cur_addr_plus8));

  // ============================================================================
  // MEMORY MODEL
  // ============================================================================
  
  reg [7:0] memory [0:4*1024*1024-1];  // 4 MB memory

  // ============================================================================
  // STATISTICS TRACKING
  // ============================================================================
  
  reg stat_clear_q;
  always @(posedge clk) stat_clear_q <= stat_clear;
  
  // Increment conditions
  wire acc_inc  = (cstate == S_IDLE) && cpu_req_valid && cpu_req_ready;
  wire miss_inc = (cstate == S_LOOKUP) && !any_hit;
  wire beat_inc = ((cstate == S_EVICT || cstate == S_FILL) && mem_delay == 0);
  
  // Statistics counters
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
  
  reg [6:0] active_line;  // Which line we're currently operating on

  always @(posedge clk) begin
    if (rst) begin
      // Reset state
      cstate <= S_IDLE;
      cpu_req_ready <= 1'b1;
      cpu_resp_valid <= 1'b0;
      beat <= 0;
      mem_delay <= 0;
      txn_inc <= 0;
      active_line <= 0;
      
      // Initialize all cache lines to invalid
      for (ii = 0; ii < LINES; ii = ii + 1) begin
        valid[ii] <= 1'b0;
        dirty[ii] <= 1'b0;
        tags[ii] <= {TAG_BITS{1'b0}};
        data[ii] <= {LINE_BITS{1'b0}};
      end
    end 
    else begin
      // Default outputs
      cpu_resp_valid <= 1'b0;
      txn_inc <= 0;
      
      // Handle cache invalidation (between test phases)
      if (invalidate) begin
        for (ii = 0; ii < LINES; ii = ii + 1) begin
          valid[ii] <= 1'b0;
          dirty[ii] <= 1'b0;
        end
      end

      case (cstate)
        // ====================================================================
        // S_IDLE: Wait for CPU request
        // ====================================================================
        S_IDLE: begin
          cpu_req_ready <= 1'b1;
          if (cpu_req_valid && cpu_req_ready) begin
            // Latch the request
            rq_write <= cpu_req_write;
            rq_addr  <= cpu_req_addr;
            rq_wdata <= cpu_req_wdata;
            rq_off   <= cpu_req_addr[OFFSET_BITS-1:0];
            // NO INDEX for fully associative!
            rq_tag   <= cpu_req_addr[ADDR_W-1:OFFSET_BITS];  // 26-bit tag
            
            cpu_req_ready <= 1'b0;
            cstate <= S_LOOKUP;
          end
        end
        
        // ====================================================================
        // S_LOOKUP: Check ALL 128 lines for hit or miss
        // ====================================================================
        S_LOOKUP: begin
          if (any_hit) begin
            // -------------------- CACHE HIT --------------------
            // Found matching tag in one of the 128 lines
            active_line <= hit_line;  // Remember which line hit
            
            if (rq_write) begin
              // Write hit: Update data and mark dirty
              data[hit_line][(word_sel*32) +: 32] <= rq_wdata;
              dirty[hit_line] <= 1'b1;
            end else begin
              // Read hit: Return data
              cpu_resp_rdata <= data[hit_line][(word_sel*32) +: 32];
            end
            
            cpu_resp_valid <= 1'b1;
            cpu_req_ready <= 1'b1;
            cstate <= S_IDLE;
          end 
          else begin
            // -------------------- CACHE MISS --------------------
            // No line contains this tag
            active_line <= victim_line;  // Select victim for replacement
            
            // Check if victim line is dirty (needs write-back)
            if (valid[victim_line] && dirty[victim_line]) begin
              // Need to evict dirty line first
              beat <= 0;
              mem_delay <= 3'd4;  // 5 cycles per beat (200MHz mem / 1GHz cpu)
              
              // Calculate address of victim line for write-back
              // Victim tag + zero offset
              cur_addr <= {tags[victim_line], {OFFSET_BITS{1'b0}}};
              txn_inc <= 1;
              cstate <= S_EVICT;
            end 
            else begin
              // Victim is clean (or invalid), proceed to fill
              beat <= 0;
              mem_delay <= 3'd4;
              cur_addr <= line_base;
              txn_inc <= 1;
              cstate <= S_FILL;
            end
          end
        end
        
        // ====================================================================
        // S_EVICT: Write back dirty cache line to memory
        // ====================================================================
        S_EVICT: begin
          if (mem_delay > 0) begin
            mem_delay <= mem_delay - 1;
          end 
          else begin
            // Write 8 bytes (one beat) to memory
            memory[cur_addr + 0] <= data[active_line][(beat*64)    +: 8];
            memory[cur_addr + 1] <= data[active_line][(beat*64+8)  +: 8];
            memory[cur_addr + 2] <= data[active_line][(beat*64+16) +: 8];
            memory[cur_addr + 3] <= data[active_line][(beat*64+24) +: 8];
            memory[cur_addr + 4] <= data[active_line][(beat*64+32) +: 8];
            memory[cur_addr + 5] <= data[active_line][(beat*64+40) +: 8];
            memory[cur_addr + 6] <= data[active_line][(beat*64+48) +: 8];
            memory[cur_addr + 7] <= data[active_line][(beat*64+56) +: 8];
            
            if (beat == 7) begin
              // Eviction complete, now fill the new line
              dirty[active_line] <= 1'b0;
              beat <= 0;
              mem_delay <= 3'd4;
              cur_addr <= line_base;
              txn_inc <= 1;  // Count the fill transaction
              cstate <= S_FILL;
            end 
            else begin
              beat <= beat + 1;
              cur_addr <= cur_addr_plus8;
              mem_delay <= 3'd4;
            end
          end
        end
        
        // ====================================================================
        // S_FILL: Load new cache line from memory
        // ====================================================================
        S_FILL: begin
          if (mem_delay > 0) begin
            mem_delay <= mem_delay - 1;
          end 
          else begin
            // Read 8 bytes (one beat) from memory
            data[active_line][(beat*64)    +: 8] <= memory[cur_addr + 0];
            data[active_line][(beat*64+8)  +: 8] <= memory[cur_addr + 1];
            data[active_line][(beat*64+16) +: 8] <= memory[cur_addr + 2];
            data[active_line][(beat*64+24) +: 8] <= memory[cur_addr + 3];
            data[active_line][(beat*64+32) +: 8] <= memory[cur_addr + 4];
            data[active_line][(beat*64+40) +: 8] <= memory[cur_addr + 5];
            data[active_line][(beat*64+48) +: 8] <= memory[cur_addr + 6];
            data[active_line][(beat*64+56) +: 8] <= memory[cur_addr + 7];
            
            if (beat == 7) begin
              // Fill complete, mark line as valid with new tag
              valid[active_line] <= 1'b1;
              tags[active_line] <= rq_tag;
              cstate <= S_RESP;
            end 
            else begin
              beat <= beat + 1;
              cur_addr <= cur_addr_plus8;
              mem_delay <= 3'd4;
            end
          end
        end
        
        // ====================================================================
        // S_RESP: Complete the CPU request
        // ====================================================================
        S_RESP: begin
          if (rq_write) begin
            // Complete write: Update data and mark dirty
            data[active_line][(word_sel*32) +: 32] <= rq_wdata;
            dirty[active_line] <= 1'b1;
          end else begin
            // Complete read: Return data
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