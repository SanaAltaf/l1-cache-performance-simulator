`timescale 1ns/1ps

// Testbench for 4-Way Set-Associative Cache
// Tests the same matrix access patterns as direct-mapped cache
// Allows comparison of cache performance between different organizations

module top_matrix_4way_tb;
  
  // Clock and reset
  reg clk = 0;
  always #0.5 clk = ~clk;   // 1 GHz clock (1ns period)
  reg rst = 1;

  // Cache control signals
  reg  stat_clear = 1'b0;
  reg  invalidate = 1'b0;

  // CPU-Cache interface
  wire        req_valid, req_write, req_ready, resp_valid;
  wire [31:0] req_addr, req_wdata, resp_rdata;

  // Test phase control
  reg  start_init = 1'b0, start_col = 1'b0, start_row = 1'b0;
  wire init_done, col_done, row_done, all_done;

  // Statistics outputs
  wire [31:0] stat_accesses, stat_misses, stat_mem_txns, stat_beats;
  wire [63:0] stat_bytes;

  // ========================================================================
  // INSTANTIATE CPU DRIVER
  // ========================================================================
  // Same CPU driver as direct-mapped cache test
  // This ensures we test the same access patterns
  
  cpu_matrix_driver #(.N(64)) u_cpu(
    .clk(clk), 
    .rst(rst),
    
    // Phase control
    .start_init(start_init), 
    .start_col(start_col), 
    .start_row(start_row),
    
    // Cache interface
    .req_valid(req_valid), 
    .req_write(req_write),
    .req_addr(req_addr), 
    .req_wdata(req_wdata),
    .req_ready(req_ready), 
    .resp_valid(resp_valid), 
    .resp_rdata(resp_rdata),
    
    // Phase completion signals
    .init_done(init_done), 
    .col_done(col_done), 
    .row_done(row_done), 
    .all_done(all_done)
  );

  // ========================================================================
  // INSTANTIATE 4-WAY SET-ASSOCIATIVE CACHE
  // ========================================================================
  
  l1_cache_4way_random u_cache(
    .clk(clk), 
    .rst(rst),
    
    // CPU interface
    .cpu_req_valid(req_valid), 
    .cpu_req_write(req_write),
    .cpu_req_addr(req_addr), 
    .cpu_req_wdata(req_wdata),
    .cpu_req_ready(req_ready), 
    .cpu_resp_valid(resp_valid),
    .cpu_resp_rdata(resp_rdata),
    
    // Control
    .stat_clear(stat_clear), 
    .invalidate(invalidate),
    
    // Statistics
    .stat_accesses(stat_accesses), 
    .stat_misses(stat_misses),
    .stat_mem_txns(stat_mem_txns), 
    .stat_beats(stat_beats), 
    .stat_bytes(stat_bytes)
  );

  // ========================================================================
  // HELPER TASKS
  // ========================================================================
  
  // Display statistics for a test phase
  task show(input [127:0] label);
    begin
      $display("\n========== %s ==========", label);
      $display("Accesses      : %0d", stat_accesses);
      $display("Misses        : %0d", stat_misses);
      $display("Hits          : %0d", stat_accesses - stat_misses);
      $display("Mem txns (64B): %0d", stat_mem_txns);
      $display("Beats (8B)    : %0d", stat_beats);
      $display("Bytes xferred : %0d", stat_bytes);
      $display("Miss Rate     : %0.2f%%", (stat_accesses > 0) ? 
                                          (100.0 * stat_misses / stat_accesses) : 0.0);
      $display("Hit Rate      : %0.2f%%", (stat_accesses > 0) ? 
                                          (100.0 * (stat_accesses - stat_misses) / stat_accesses) : 0.0);
    end
  endtask

  // Clear statistics and invalidate cache between phases
  task clear_and_invalidate;
    begin
      @(posedge clk);
      stat_clear <= 1'b1;
      invalidate <= 1'b1;
      repeat(5) @(posedge clk);
      stat_clear <= 1'b0;
      invalidate <= 1'b0;
      repeat(5) @(posedge clk);
    end
  endtask

  // ========================================================================
  // CYCLE COUNTING
  // ========================================================================
  
  integer cycle_count = 0;
  integer phase_start_cycle = 0;
  
  always @(posedge clk) begin
    if (!rst) cycle_count = cycle_count + 1;
  end

  // ========================================================================
  // TEST STIMULUS
  // ========================================================================
  
  initial begin
    $display("========================================");
    $display("4-Way Set-Associative Cache Test");
    $display("Matrix: 64×64 = 4,096 elements = 16 KB");
    $display("Cache: 8 KB (32 sets × 4 ways × 64 bytes)");
    $display("Replacement: Random");
    $display("========================================\n");
    
    // Initial reset
    repeat(8) @(posedge clk);
    rst = 0;
    repeat(20) @(posedge clk);

    // ========================================================================
    // PHASE 1: INIT - Row-major matrix initialization
    // ========================================================================
    // This phase initializes the matrix in row-major order:
    // for (i=0; i<64; i++)
    //   for (j=0; j<64; j++)
    //     matrix[i][j] = i*64 + j;
    
    $display("\n[%0t] Starting INIT phase (row-major writes)...", $time);
    clear_and_invalidate();
    phase_start_cycle = cycle_count;
    
    @(posedge clk);
    start_init <= 1'b1; 
    @(posedge clk); 
    start_init <= 1'b0;
    @(posedge init_done);
    
    repeat(10) @(posedge clk);
    $display("[%0t] INIT complete in %0d cycles", $time, cycle_count - phase_start_cycle);
    show("Init phase (row-major)");

    // ========================================================================
    // PHASE 2: COLUMN-MAJOR - Poor locality access pattern
    // ========================================================================
    // This phase accesses the matrix in column-major order:
    // for (j=0; j<64; j++)        // Column (outer)
    //   for (i=0; i<64; i++)      // Row (inner)
    //     matrix[i][j] *= 2;      // Read-modify-write
    //
    // This creates a stride of 64 elements (256 bytes) between consecutive accesses,
    // causing poor cache performance in direct-mapped cache.
    // With 4-way associativity, we expect BETTER performance than direct-mapped!
    
    $display("\n[%0t] Starting COLUMN-MAJOR phase (j outer, i inner)...", $time);
    clear_and_invalidate();
    phase_start_cycle = cycle_count;
    
    @(posedge clk);
    start_col <= 1'b1; 
    @(posedge clk); 
    start_col <= 1'b0;
    @(posedge col_done);
    
    repeat(10) @(posedge clk);
    $display("[%0t] COLUMN-MAJOR complete in %0d cycles", $time, cycle_count - phase_start_cycle);
    show("Column-major phase");

    // ========================================================================
    // PHASE 3: ROW-MAJOR - Good locality access pattern
    // ========================================================================
    // This phase accesses the matrix in row-major order:
    // for (i=0; i<64; i++)        // Row (outer)
    //   for (j=0; j<64; j++)      // Column (inner)
    //     matrix[i][j] *= 2;      // Read-modify-write
    //
    // This creates sequential access pattern with excellent spatial locality.
    // Should perform similarly to direct-mapped for this pattern.
    
    $display("\n[%0t] Starting ROW-MAJOR phase (i outer, j inner)...", $time);
    clear_and_invalidate();
    phase_start_cycle = cycle_count;
    
    @(posedge clk);
    start_row <= 1'b1; 
    @(posedge clk); 
    start_row <= 1'b0;
    @(posedge row_done);
    
    repeat(10) @(posedge clk);
    $display("[%0t] ROW-MAJOR complete in %0d cycles", $time, cycle_count - phase_start_cycle);
    show("Row-major phase");
    
    // ========================================================================
    // TEST COMPLETE
    // ========================================================================
    
    $display("\n========================================");
    $display("        ALL PHASES COMPLETE");
    $display("========================================");
    $display("\nKEY FINDINGS:");
    $display("4-way set-associative cache with random replacement");
    $display("should show BETTER performance than direct-mapped");
    $display("for column-major access (reduced conflicts).");
    $display("");
    $display("Expected improvements:");
    $display("- Column-major: Lower miss rate (more ways = fewer conflicts)");
    $display("- Row-major: Similar to direct-mapped (already optimal)");
    $display("========================================\n");
    
    $finish;
  end

endmodule