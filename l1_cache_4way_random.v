// 4-Way Set-Associative L1 D-Cache with Random Replacement
// Configuration: 8 KB cache, 32 sets, 4 ways, 64-byte lines
// Part (b) of Mini Project 2: Associative Cache with Random Replacement

`include "alu_gates_64.v"
`include "addr_alu.v"
`include "regs_and_counters.v"

module l1_cache_4way_random #(
  parameter ADDR_W=32,       // Address width
  parameter LINE_BYTES=64,   // Bytes per cache line
  parameter LINE_BITS=512,   // Bits per cache line (64 bytes × 8)
  parameter L1_BYTES=8192,   // Total cache size (8 KB)
  parameter WAYS=4,          // Number of ways (4-way associative)
  parameter SETS=32,         // Number of sets (32 sets)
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
  // ADDRESS FIELD CALCULATIONS
  // ============================================================================
  // For 4-way set-associative with 32 sets:
  // - Offset: 6 bits (64 bytes per line = 2^6)
  // - Index (Set): 5 bits (32 sets = 2^5)
  // - Tag: 21 bits (32 - 6 - 5)
  
  localparam OFFSET_BITS = 6;  // log2(64)
  localparam INDEX_BITS = 5;   // log2(32)
  localparam TAG_BITS = ADDR_W - OFFSET_BITS - INDEX_BITS;  // 21 bits

  // ============================================================================
  // CACHE STORAGE ARRAYS
  // ============================================================================
  // Each set has 4 ways, each way has valid, dirty, tag, and data
  
  reg                    valid [0:SETS-1][0:WAYS-1];  // Valid bit per way per set
  reg                    dirty [0:SETS-1][0:WAYS-1];  // Dirty bit per way per set
  reg [TAG_BITS-1:0]     tags  [0:SETS-1][0:WAYS-1];  // Tag per way per set
  reg [LINE_BITS-1:0]    data  [0:SETS-1][0:WAYS-1];  // Data per way per set

  integer ii, jj;  // Loop variables for initialization

  // ============================================================================
  // REQUEST LATCHING
  // ============================================================================
  // Latch the incoming request for processing
  
  reg                  rq_write;
  reg [ADDR_W-1:0]     rq_addr;
  reg [31:0]           rq_wdata;
  reg [INDEX_BITS-1:0] rq_index;      // Which set (5 bits)
  reg [TAG_BITS-1:0]   rq_tag;        // Tag to compare (21 bits)
  reg [OFFSET_BITS-1:0] rq_off;       // Offset within line (6 bits)

  // Word select within cache line (4 words per line for offset addressing)
  wire [3:0] word_sel = rq_off[5:2];  // Select which 32-bit word

  // ============================================================================
  // HIT/MISS DETECTION
  // ============================================================================
  // Check all 4 ways in parallel to find if tag matches
  
  wire [WAYS-1:0] way_hit;     // Hit indicator for each way
  wire            any_hit;      // True if any way hits
  wire [1:0]      hit_way;      // Which way had the hit (0-3)

  // Generate hit detection for each way
  genvar w;
  generate
    for (w = 0; w < WAYS; w = w + 1) begin: HIT_DETECT
      // Check if this way has valid data with matching tag
      wire tag_match = (tags[rq_index][w] == rq_tag);
      assign way_hit[w] = valid[rq_index][w] && tag_match;
    end
  endgenerate

  // Any hit if any way matches
  assign any_hit = |way_hit;  // OR reduction

  // Priority encoder to find which way hit (lowest way number has priority)
  assign hit_way = way_hit[0] ? 2'd0 :
                   way_hit[1] ? 2'd1 :
                   way_hit[2] ? 2'd2 : 2'd3;

  // ============================================================================
  // REPLACEMENT POLICY - RANDOM
  // ============================================================================
  // Use a simple counter-based pseudo-random number generator
  // In hardware, this is sufficient for random replacement
  
  reg [1:0] random_way;  // Random way selector (0-3)
  
  // Simple 2-bit counter that cycles through ways
  // This provides pseudo-random replacement
  always @(posedge clk) begin
    if (rst)
      random_way <= 2'd0;
    else
      random_way <= random_way + 2'd1;  // Increment on every cycle
  end

  // ============================================================================
  // VICTIM SELECTION
  // ============================================================================
  // When we have a miss, we need to choose which way to replace
  // Strategy:
  // 1. If any way is invalid (empty), use that
  // 2. Otherwise, use random replacement
  
  reg [1:0] victim_way;  // Which way to replace on miss
  
  // Find first invalid way, or use random if all valid
  always @(*) begin
    if (!valid[rq_index][0])
      victim_way = 2'd0;
    else if (!valid[rq_index][1])
      victim_way = 2'd1;
    else if (!valid[rq_index][2])
      victim_way = 2'd2;
    else if (!valid[rq_index][3])
      victim_way = 2'd3;
    else
      victim_way = random_way;  // All valid, use random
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
  // Memory operates in beats (8-byte transfers)
  // A full cache line (64 bytes) requires 8 beats
  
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
  // Simple array representing main memory
  // In real hardware, this would be external DRAM
  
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
  
  reg [1:0] active_way;  // Which way we're currently operating on

  always @(posedge clk) begin
    if (rst) begin
      // Reset state
      cstate <= S_IDLE;
      cpu_req_ready <= 1'b1;
      cpu_resp_valid <= 1'b0;
      beat <= 0;
      mem_delay <= 0;
      txn_inc <= 0;
      active_way <= 0;
      
      // Initialize all cache lines to invalid
      for (ii = 0; ii < SETS; ii = ii + 1) begin
        for (jj = 0; jj < WAYS; jj = jj + 1) begin
          valid[ii][jj] <= 1'b0;
          dirty[ii][jj] <= 1'b0;
          tags[ii][jj] <= {TAG_BITS{1'b0}};
          data[ii][jj] <= {LINE_BITS{1'b0}};
        end
      end
    end 
    else begin
      // Default outputs
      cpu_resp_valid <= 1'b0;
      txn_inc <= 0;
      
      // Handle cache invalidation (between test phases)
      if (invalidate) begin
        for (ii = 0; ii < SETS; ii = ii + 1) begin
          for (jj = 0; jj < WAYS; jj = jj + 1) begin
            valid[ii][jj] <= 1'b0;
            dirty[ii][jj] <= 1'b0;
          end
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
            rq_index <= cpu_req_addr[OFFSET_BITS +: INDEX_BITS];
            rq_tag   <= cpu_req_addr[OFFSET_BITS+INDEX_BITS +: TAG_BITS];
            
            cpu_req_ready <= 1'b0;
            cstate <= S_LOOKUP;
          end
        end
        
        // ====================================================================
        // S_LOOKUP: Check for cache hit or miss
        // ====================================================================
        S_LOOKUP: begin
          if (any_hit) begin
            // -------------------- CACHE HIT --------------------
            active_way <= hit_way;  // Remember which way hit
            
            if (rq_write) begin
              // Write hit: Update data and mark dirty
              data[rq_index][hit_way][(word_sel*32) +: 32] <= rq_wdata;
              dirty[rq_index][hit_way] <= 1'b1;
            end else begin
              // Read hit: Return data
              cpu_resp_rdata <= data[rq_index][hit_way][(word_sel*32) +: 32];
            end
            
            cpu_resp_valid <= 1'b1;
            cpu_req_ready <= 1'b1;
            cstate <= S_IDLE;
          end 
          else begin
            // -------------------- CACHE MISS --------------------
            active_way <= victim_way;  // Select victim for replacement
            
            // Check if victim line is dirty (needs write-back)
            if (valid[rq_index][victim_way] && dirty[rq_index][victim_way]) begin
              // Need to evict dirty line first
              beat <= 0;
              mem_delay <= 3'd4;  // 5 cycles per beat (200MHz mem / 1GHz cpu)
              
              // Calculate address of victim line for write-back
              cur_addr <= {tags[rq_index][victim_way], rq_index, {OFFSET_BITS{1'b0}}};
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
            memory[cur_addr + 0] <= data[rq_index][active_way][(beat*64)    +: 8];
            memory[cur_addr + 1] <= data[rq_index][active_way][(beat*64+8)  +: 8];
            memory[cur_addr + 2] <= data[rq_index][active_way][(beat*64+16) +: 8];
            memory[cur_addr + 3] <= data[rq_index][active_way][(beat*64+24) +: 8];
            memory[cur_addr + 4] <= data[rq_index][active_way][(beat*64+32) +: 8];
            memory[cur_addr + 5] <= data[rq_index][active_way][(beat*64+40) +: 8];
            memory[cur_addr + 6] <= data[rq_index][active_way][(beat*64+48) +: 8];
            memory[cur_addr + 7] <= data[rq_index][active_way][(beat*64+56) +: 8];
            
            if (beat == 7) begin
              // Eviction complete, now fill the new line
              dirty[rq_index][active_way] <= 1'b0;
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
            data[rq_index][active_way][(beat*64)    +: 8] <= memory[cur_addr + 0];
            data[rq_index][active_way][(beat*64+8)  +: 8] <= memory[cur_addr + 1];
            data[rq_index][active_way][(beat*64+16) +: 8] <= memory[cur_addr + 2];
            data[rq_index][active_way][(beat*64+24) +: 8] <= memory[cur_addr + 3];
            data[rq_index][active_way][(beat*64+32) +: 8] <= memory[cur_addr + 4];
            data[rq_index][active_way][(beat*64+40) +: 8] <= memory[cur_addr + 5];
            data[rq_index][active_way][(beat*64+48) +: 8] <= memory[cur_addr + 6];
            data[rq_index][active_way][(beat*64+56) +: 8] <= memory[cur_addr + 7];
            
            if (beat == 7) begin
              // Fill complete, mark line as valid with new tag
              valid[rq_index][active_way] <= 1'b1;
              tags[rq_index][active_way] <= rq_tag;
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
            data[rq_index][active_way][(word_sel*32) +: 32] <= rq_wdata;
            dirty[rq_index][active_way] <= 1'b1;
          end else begin
            // Complete read: Return data
            cpu_resp_rdata <= data[rq_index][active_way][(word_sel*32) +: 32];
          end
          
          cpu_resp_valid <= 1'b1;
          cpu_req_ready <= 1'b1;
          cstate <= S_IDLE;
        end
      endcase
    end
  end

endmodule