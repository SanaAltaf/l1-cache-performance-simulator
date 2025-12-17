// 4-Way Set-Associative L1 D-Cache with LRU Replacement
// Configuration: 8 KB cache, 32 sets, 4 ways, 64-byte lines
// Part (c) EXTRA CREDIT: Associative Cache with LRU Replacement

`include "alu_gates_64.v"
`include "addr_alu.v"
`include "regs_and_counters.v"

module l1_cache_4way_lru #(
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
  localparam OFFSET_BITS = 6;  // log2(64)
  localparam INDEX_BITS = 5;   // log2(32)
  localparam TAG_BITS = ADDR_W - OFFSET_BITS - INDEX_BITS;  // 21 bits

  // ============================================================================
  // CACHE STORAGE ARRAYS
  // ============================================================================
  reg                    valid [0:SETS-1][0:WAYS-1];
  reg                    dirty [0:SETS-1][0:WAYS-1];
  reg [TAG_BITS-1:0]     tags  [0:SETS-1][0:WAYS-1];
  reg [LINE_BITS-1:0]    data  [0:SETS-1][0:WAYS-1];
  
  // ============================================================================
  // LRU TRACKING
  // ============================================================================
  // For 4-way set-associative, we use 3 LRU bits per set
  // This implements a pseudo-LRU tree structure:
  //
  //           bit0
  //          /    \
  //       bit1    bit2
  //       /  \    /  \
  //     W0  W1  W2  W3
  //
  // Each bit indicates which subtree was more recently used
  // bit0: 0=left(W0,W1), 1=right(W2,W3)
  // bit1: 0=W0, 1=W1
  // bit2: 0=W2, 1=W3
  //
  // To find LRU: Follow bits in opposite direction
  // To update: Set bits toward accessed way

  reg [2:0] lru_bits [0:SETS-1];  // 3 bits per set for pseudo-LRU

  integer ii, jj;

  // ============================================================================
  // REQUEST LATCHING
  // ============================================================================
  reg                  rq_write;
  reg [ADDR_W-1:0]     rq_addr;
  reg [31:0]           rq_wdata;
  reg [INDEX_BITS-1:0] rq_index;
  reg [TAG_BITS-1:0]   rq_tag;
  reg [OFFSET_BITS-1:0] rq_off;

  wire [3:0] word_sel = rq_off[5:2];

  // ============================================================================
  // HIT/MISS DETECTION
  // ============================================================================
  wire [WAYS-1:0] way_hit;
  wire            any_hit;
  wire [1:0]      hit_way;

  genvar w;
  generate
    for (w = 0; w < WAYS; w = w + 1) begin: HIT_DETECT
      wire tag_match = (tags[rq_index][w] == rq_tag);
      assign way_hit[w] = valid[rq_index][w] && tag_match;
    end
  endgenerate

  assign any_hit = |way_hit;
  assign hit_way = way_hit[0] ? 2'd0 :
                   way_hit[1] ? 2'd1 :
                   way_hit[2] ? 2'd2 : 2'd3;

  // ============================================================================
  // LRU VICTIM SELECTION
  // ============================================================================
  // Determine which way to replace using pseudo-LRU tree
  //
  // LRU selection logic:
  // - Follow tree in opposite direction of LRU bits
  // - If bit=0, LRU is on right; if bit=1, LRU is on left
  //
  // Example: lru_bits = 3'b101
  //   bit[0]=1 → LRU in left subtree (W0 or W1)
  //   bit[1]=0 → LRU is W1
  //   Result: way 1 is LRU

  reg [1:0] victim_way;
  
  always @(*) begin
    // First check for any invalid way (empty slots)
    if (!valid[rq_index][0])
      victim_way = 2'd0;
    else if (!valid[rq_index][1])
      victim_way = 2'd1;
    else if (!valid[rq_index][2])
      victim_way = 2'd2;
    else if (!valid[rq_index][3])
      victim_way = 2'd3;
    else begin
      // All ways valid, use LRU policy
      // Decode pseudo-LRU tree
      if (lru_bits[rq_index][0] == 0) begin
        // LRU in right subtree (W2 or W3)
        if (lru_bits[rq_index][2] == 0)
          victim_way = 2'd3;  // W3 is LRU
        else
          victim_way = 2'd2;  // W2 is LRU
      end else begin
        // LRU in left subtree (W0 or W1)
        if (lru_bits[rq_index][1] == 0)
          victim_way = 2'd1;  // W1 is LRU
        else
          victim_way = 2'd0;  // W0 is LRU
      end
    end
  end

  // ============================================================================
  // LRU UPDATE LOGIC
  // ============================================================================
  // Update LRU bits when a way is accessed (hit or fill)
  // Set bits along path to accessed way
  //
  // Update rules for pseudo-LRU:
  // - Way 0 accessed: bit[0]=0 (left), bit[1]=0 (W0)
  // - Way 1 accessed: bit[0]=0 (left), bit[1]=1 (W1)
  // - Way 2 accessed: bit[0]=1 (right), bit[2]=0 (W2)
  // - Way 3 accessed: bit[0]=1 (right), bit[2]=1 (W3)

  task update_lru;
    input [INDEX_BITS-1:0] set_idx;
    input [1:0] accessed_way;
    begin
      case (accessed_way)
        2'd0: begin  // Way 0 accessed
          lru_bits[set_idx][0] <= 1'b0;  // Point to left subtree
          lru_bits[set_idx][1] <= 1'b0;  // Point to W0
        end
        2'd1: begin  // Way 1 accessed
          lru_bits[set_idx][0] <= 1'b0;  // Point to left subtree
          lru_bits[set_idx][1] <= 1'b1;  // Point to W1
        end
        2'd2: begin  // Way 2 accessed
          lru_bits[set_idx][0] <= 1'b1;  // Point to right subtree
          lru_bits[set_idx][2] <= 1'b0;  // Point to W2
        end
        2'd3: begin  // Way 3 accessed
          lru_bits[set_idx][0] <= 1'b1;  // Point to right subtree
          lru_bits[set_idx][2] <= 1'b1;  // Point to W3
        end
      endcase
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
  // STATISTICS TRACKING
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
  reg [1:0] active_way;

  always @(posedge clk) begin
    if (rst) begin
      cstate <= S_IDLE;
      cpu_req_ready <= 1'b1;
      cpu_resp_valid <= 1'b0;
      beat <= 0;
      mem_delay <= 0;
      txn_inc <= 0;
      active_way <= 0;
      
      for (ii = 0; ii < SETS; ii = ii + 1) begin
        lru_bits[ii] <= 3'b000;  // Initialize LRU bits
        for (jj = 0; jj < WAYS; jj = jj + 1) begin
          valid[ii][jj] <= 1'b0;
          dirty[ii][jj] <= 1'b0;
          tags[ii][jj] <= {TAG_BITS{1'b0}};
          data[ii][jj] <= {LINE_BITS{1'b0}};
        end
      end
    end 
    else begin
      cpu_resp_valid <= 1'b0;
      txn_inc <= 0;
      
      if (invalidate) begin
        for (ii = 0; ii < SETS; ii = ii + 1) begin
          for (jj = 0; jj < WAYS; jj = jj + 1) begin
            valid[ii][jj] <= 1'b0;
            dirty[ii][jj] <= 1'b0;
          end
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
            rq_index <= cpu_req_addr[OFFSET_BITS +: INDEX_BITS];
            rq_tag   <= cpu_req_addr[OFFSET_BITS+INDEX_BITS +: TAG_BITS];
            
            cpu_req_ready <= 1'b0;
            cstate <= S_LOOKUP;
          end
        end
        
        S_LOOKUP: begin
          if (any_hit) begin
            // ==================== CACHE HIT ====================
            active_way <= hit_way;
            
            // UPDATE LRU: Mark this way as most recently used
            update_lru(rq_index, hit_way);
            
            if (rq_write) begin
              data[rq_index][hit_way][(word_sel*32) +: 32] <= rq_wdata;
              dirty[rq_index][hit_way] <= 1'b1;
            end else begin
              cpu_resp_rdata <= data[rq_index][hit_way][(word_sel*32) +: 32];
            end
            
            cpu_resp_valid <= 1'b1;
            cpu_req_ready <= 1'b1;
            cstate <= S_IDLE;
          end 
          else begin
            // ==================== CACHE MISS ====================
            active_way <= victim_way;
            
            if (valid[rq_index][victim_way] && dirty[rq_index][victim_way]) begin
              beat <= 0;
              mem_delay <= 3'd4;
              cur_addr <= {tags[rq_index][victim_way], rq_index, {OFFSET_BITS{1'b0}}};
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
            memory[cur_addr + 0] <= data[rq_index][active_way][(beat*64)    +: 8];
            memory[cur_addr + 1] <= data[rq_index][active_way][(beat*64+8)  +: 8];
            memory[cur_addr + 2] <= data[rq_index][active_way][(beat*64+16) +: 8];
            memory[cur_addr + 3] <= data[rq_index][active_way][(beat*64+24) +: 8];
            memory[cur_addr + 4] <= data[rq_index][active_way][(beat*64+32) +: 8];
            memory[cur_addr + 5] <= data[rq_index][active_way][(beat*64+40) +: 8];
            memory[cur_addr + 6] <= data[rq_index][active_way][(beat*64+48) +: 8];
            memory[cur_addr + 7] <= data[rq_index][active_way][(beat*64+56) +: 8];
            
            if (beat == 7) begin
              dirty[rq_index][active_way] <= 1'b0;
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
            data[rq_index][active_way][(beat*64)    +: 8] <= memory[cur_addr + 0];
            data[rq_index][active_way][(beat*64+8)  +: 8] <= memory[cur_addr + 1];
            data[rq_index][active_way][(beat*64+16) +: 8] <= memory[cur_addr + 2];
            data[rq_index][active_way][(beat*64+24) +: 8] <= memory[cur_addr + 3];
            data[rq_index][active_way][(beat*64+32) +: 8] <= memory[cur_addr + 4];
            data[rq_index][active_way][(beat*64+40) +: 8] <= memory[cur_addr + 5];
            data[rq_index][active_way][(beat*64+48) +: 8] <= memory[cur_addr + 6];
            data[rq_index][active_way][(beat*64+56) +: 8] <= memory[cur_addr + 7];
            
            if (beat == 7) begin
              valid[rq_index][active_way] <= 1'b1;
              tags[rq_index][active_way] <= rq_tag;
              
              // UPDATE LRU: Mark filled way as most recently used
              update_lru(rq_index, active_way);
              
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
            data[rq_index][active_way][(word_sel*32) +: 32] <= rq_wdata;
            dirty[rq_index][active_way] <= 1'b1;
          end else begin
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