`timescale 1ns/1ps

// Testbench for Fully Associative Cache
// Tests the same matrix access patterns as direct-mapped cache
// Part (b): Associative Cache with Random Replacement

module top_matrix_fully_assoc_tb;
  
  reg clk = 0;
  always #0.5 clk = ~clk;   // 1 GHz clock
  reg rst = 1;

  reg  stat_clear = 1'b0;
  reg  invalidate = 1'b0;

  wire        req_valid, req_write, req_ready, resp_valid;
  wire [31:0] req_addr, req_wdata, resp_rdata;

  reg  start_init = 1'b0, start_col = 1'b0, start_row = 1'b0;
  wire init_done, col_done, row_done, all_done;

  wire [31:0] stat_accesses, stat_misses, stat_mem_txns, stat_beats;
  wire [63:0] stat_bytes;

  // ========================================================================
  // INSTANTIATE CPU DRIVER
  // ========================================================================
  cpu_matrix_driver #(.N(64)) u_cpu(
    .clk(clk), 
    .rst(rst),
    .start_init(start_init), 
    .start_col(start_col), 
    .start_row(start_row),
    .req_valid(req_valid), 
    .req_write(req_write),
    .req_addr(req_addr), 
    .req_wdata(req_wdata),
    .req_ready(req_ready), 
    .resp_valid(resp_valid), 
    .resp_rdata(resp_rdata),
    .init_done(init_done), 
    .col_done(col_done), 
    .row_done(row_done), 
    .all_done(all_done)
  );

  // ========================================================================
  // INSTANTIATE FULLY ASSOCIATIVE CACHE
  // ========================================================================
  l1_cache_fully_assoc_random u_cache(
    .clk(clk), 
    .rst(rst),
    .cpu_req_valid(req_valid), 
    .cpu_req_write(req_write),
    .cpu_req_addr(req_addr), 
    .cpu_req_wdata(req_wdata),
    .cpu_req_ready(req_ready), 
    .cpu_resp_valid(resp_valid),
    .cpu_resp_rdata(resp_rdata),
    .stat_clear(stat_clear), 
    .invalidate(invalidate),
    .stat_accesses(stat_accesses), 
    .stat_misses(stat_misses),
    .stat_mem_txns(stat_mem_txns), 
    .stat_beats(stat_beats), 
    .stat_bytes(stat_bytes)
  );

  // ========================================================================
  // HELPER TASKS
  // ========================================================================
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
    $display("Fully Associative Cache Test");
    $display("Matrix: 64×64 = 4,096 elements = 16 KB");
    $display("Cache: 8 KB (128 lines, NO sets!)");
    $display("Organization: FULLY ASSOCIATIVE");
    $display("Replacement: Random");
    $display("========================================");
    $display("\nKEY FEATURE: Any address can map to ANY of the 128 lines");
    $display("Address breakdown: TAG (26 bits) | OFFSET (6 bits)");
    $display("No INDEX field - this is what makes it fully associative!");
    $display("========================================\n");
    
    repeat(8) @(posedge clk);
    rst = 0;
    repeat(20) @(posedge clk);

    // ========================================================================
    // PHASE 1: INIT
    // ========================================================================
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
    // PHASE 2: COLUMN-MAJOR
    // ========================================================================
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
    // PHASE 3: ROW-MAJOR
    // ========================================================================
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
    
    $display("\n========================================");
    $display("        ALL PHASES COMPLETE");
    $display("========================================");
    $display("\nKEY FINDINGS:");
    $display("Fully associative cache should show BEST performance:");
    $display("- NO conflict misses (any line can hold any address)");
    $display("- Only capacity misses (when all 128 lines full)");
    $display("- Expected column-major miss rate: ~20-25%");
    $display("  (vs ~50% for direct-mapped)");
    $display("");
    $display("This is the IDEAL case - maximum flexibility!");
    $display("But hardware cost is HIGH (128 parallel comparators)");
    $display("========================================\n");
    
    $finish;
  end

endmodule