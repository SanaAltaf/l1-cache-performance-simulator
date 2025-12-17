`timescale 1ns/1ps

// Testbench with FINAL FIXED CPU driver

module top_matrix_FINAL_tb;
  
  reg clk = 0;
  always #0.5 clk = ~clk;
  reg rst = 1;

  reg  stat_clear = 1'b0;
  reg  invalidate = 1'b0;

  wire        req_valid, req_write, req_ready, resp_valid;
  wire [31:0] req_addr, req_wdata, resp_rdata;

  reg  start_init = 1'b0, start_col = 1'b0, start_row = 1'b0;
  wire init_done, col_done, row_done, all_done;

  wire [31:0] stat_accesses, stat_misses, stat_mem_txns, stat_beats;
  wire [63:0] stat_bytes;

  // Use FINAL CPU driver module
  cpu_matrix_driver_FINAL #(.N(64)) u_cpu(
    .clk(clk), .rst(rst),
    .start_init(start_init), .start_col(start_col), .start_row(start_row),
    .req_valid(req_valid), .req_write(req_write),
    .req_addr(req_addr), .req_wdata(req_wdata),
    .req_ready(req_ready), .resp_valid(resp_valid), .resp_rdata(resp_rdata),
    .init_done(init_done), .col_done(col_done), .row_done(row_done), .all_done(all_done)
  );

  l1_cache_fully_assoc_random u_cache(
    .clk(clk), .rst(rst),
    .cpu_req_valid(req_valid), .cpu_req_write(req_write),
    .cpu_req_addr(req_addr), .cpu_req_wdata(req_wdata),
    .cpu_req_ready(req_ready), .cpu_resp_valid(resp_valid),
    .cpu_resp_rdata(resp_rdata),
    .stat_clear(stat_clear), .invalidate(invalidate),
    .stat_accesses(stat_accesses), .stat_misses(stat_misses),
    .stat_mem_txns(stat_mem_txns), .stat_beats(stat_beats), .stat_bytes(stat_bytes)
  );

  task show(input [127:0] label);
    begin
      $display("\n========== %s ==========", label);
      $display("Accesses      : %0d", stat_accesses);
      $display("Misses        : %0d", stat_misses);
      $display("Miss Rate     : %0.2f%%", (stat_accesses > 0) ? 
                                          (100.0 * stat_misses / stat_accesses) : 0.0);
      $display("Mem txns (64B): %0d", stat_mem_txns);
      $display("Bytes xferred : %0d", stat_bytes);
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

  initial begin
    $display("========================================");
    $display("FINAL TEST - Fully Associative Random");
    $display("With CORRECTED column-major loop!");
    $display("========================================\n");
    
    repeat(8) @(posedge clk);
    rst = 0;
    repeat(20) @(posedge clk);

    $display("\n[%0t] === INIT PHASE ===", $time);
    clear_and_invalidate();
    @(posedge clk); start_init <= 1'b1; 
    @(posedge clk); start_init <= 1'b0;
    @(posedge init_done);
    repeat(10) @(posedge clk);
    show("Init phase");

    $display("\n[%0t] === COLUMN-MAJOR PHASE ===", $time);
    $display("Expected: HIGH miss rate (~20-30%%)");
    clear_and_invalidate();
    @(posedge clk); start_col <= 1'b1; 
    @(posedge clk); start_col <= 1'b0;
    @(posedge col_done);
    repeat(10) @(posedge clk);
    show("Column-major phase");

    $display("\n[%0t] === ROW-MAJOR PHASE ===", $time);
    $display("Expected: LOW miss rate (~3%%)");
    clear_and_invalidate();
    @(posedge clk); start_row <= 1'b1; 
    @(posedge clk); start_row <= 1'b0;
    @(posedge row_done);
    repeat(10) @(posedge clk);
    show("Row-major phase");
    
    $display("\n========================================");
    $display("ALL PHASES COMPLETE");
    $display("========================================\n");
    
    $finish;
  end

endmodule