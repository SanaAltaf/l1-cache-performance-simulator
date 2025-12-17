`include "alu_gates_64.v"
`include "addr_alu.v"
`include "eq_alu.v"

// FINAL FIX - Column-major loop order corrected!
// The issue was: checking j==63 first makes j the inner loop
// For column-major, we need i to be inner (fast), j to be outer (slow)

module cpu_matrix_driver_FINAL #(
  parameter ADDR_W=32, N=64
)(
  input  wire              clk, rst,
  input  wire              start_init,
  input  wire              start_col,
  input  wire              start_row,
  output reg               req_valid,
  output reg               req_write,
  output reg  [ADDR_W-1:0] req_addr,
  output reg  [31:0]       req_wdata,
  input  wire              req_ready,
  input  wire              resp_valid,
  input  wire [31:0]       resp_rdata,
  output reg               init_done,
  output reg               col_done,
  output reg               row_done,
  output reg               all_done
);
  localparam BASE = 32'h0000_0000;
  reg [6:0] i, j;

  wire [31:0] i_z = {25'd0,i};
  wire [31:0] j_z = {25'd0,j};
  wire [31:0] i_mul64, idx_sum, byte_off, addr_plus;
  shl6 #(32) SH6(.a(i_z), .y(i_mul64));
  wire co1, co2;
  add_rc #(32) A1(.a(i_mul64), .b(j_z), .cin(1'b0), .sum(idx_sum), .cout(co1));
  shl2 #(32) SH2(.a(idx_sum), .y(byte_off));
  add_rc #(32) A2(.a(byte_off), .b(BASE), .cin(1'b0), .sum(addr_plus), .cout(co2));

  reg  [31:0] loaded;
  wire [31:0] doubled; 
  shl1 #(32) SH1(.a(loaded), .y(doubled));

  wire ieq63, jeq63; 
  eqN #(7) EQI(.a(i), .b(7'd63), .y(ieq63)); 
  eqN #(7) EQJ(.a(j), .b(7'd63), .y(jeq63));

  wire [6:0] i_next, j_next;
  add_rc #(7) AI(.a(i), .b(7'b0000001), .cin(1'b0), .sum(i_next), .cout());
  add_rc #(7) AJ(.a(j), .b(7'b0000001), .cin(1'b0), .sum(j_next), .cout());

  typedef enum logic [4:0] {
    W_INIT, S_INIT_STORE, S_INIT_ADV,
    W_COL, S_COL_LOAD, S_COL_MUL, S_COL_STORE, S_COL_ADV,
    W_ROW, S_ROW_LOAD, S_ROW_MUL, S_ROW_STORE, S_ROW_ADV,
    S_DONE
  } state_t;
  state_t st;

  always @(posedge clk) begin
    if (rst) begin
      st<=W_INIT; i<=0; j<=0;
      req_valid<=0; req_write<=0; req_addr<=0; req_wdata<=0;
      loaded<=0;
      init_done<=0; col_done<=0; row_done<=0; all_done<=0;
    end else begin
      req_valid<=0;
      init_done<=0; col_done<=0; row_done<=0; all_done<=0;

      case (st)
        // ====================================================================
        // INIT: Row-major writes
        // ====================================================================
        W_INIT: begin
          if (start_init) begin i<=0; j<=0; st<=S_INIT_STORE; end
        end
        S_INIT_STORE: if (req_ready) begin
          req_valid<=1; req_write<=1; req_addr<=addr_plus; req_wdata<=idx_sum; st<=S_INIT_ADV;
        end
        S_INIT_ADV: if (resp_valid) begin
          if (jeq63) begin
            j<=0;
            if (ieq63) begin init_done<=1'b1; st<=W_COL; end
            else begin i<=i_next; st<=S_INIT_STORE; end
          end else begin
            j<=j_next; st<=S_INIT_STORE;
          end
        end

        // ====================================================================
        // COLUMN-MAJOR: for (j=0; j<64; j++) for (i=0; i<64; i++) matrix[i][j]
        // Access pattern: [0][0], [1][0], [2][0], ..., [63][0], [0][1], ...
        // ====================================================================
        W_COL: begin
          if (start_col) begin 
            $display("[CPU-FINAL] Starting COLUMN-MAJOR: for j, for i");
            i<=0; j<=0; st<=S_COL_LOAD; 
          end
        end
        
        S_COL_LOAD: if (req_ready) begin 
          req_valid<=1; req_write<=0; req_addr<=addr_plus; 
          // Debug first few
          if (i < 4 && j < 2) 
            $display("[COL-DBG] i=%0d, j=%0d, addr=0x%h", i, j, addr_plus);
          st<=S_COL_MUL; 
        end
        
        S_COL_MUL: if (resp_valid) begin 
          loaded<=resp_rdata; st<=S_COL_STORE; 
        end
        
        S_COL_STORE: if (req_ready) begin 
          req_valid<=1; req_write<=1; req_addr<=addr_plus; req_wdata<=doubled; st<=S_COL_ADV; 
        end
        
        S_COL_ADV: if (resp_valid) begin
          // KEY: Check inner loop (i) first!
          // i is INNER (0→63, fast)
          // j is OUTER (0→63, slow)
          
          if (ieq63) begin          // Inner loop done (i reached 63)
            i <= 0;                 // Reset inner
            if (jeq63) begin        // Outer also done
              j <= 0;
              col_done <= 1'b1; 
              $display("[CPU-FINAL] COL done: accessed [i][j] with i inner, j outer");
              st <= W_ROW; 
            end else begin          // Continue outer loop
              j <= j_next;          // Increment j (outer)
              st <= S_COL_LOAD;
            end
          end else begin            // Continue inner loop
            i <= i_next;            // Increment i (inner)
            st <= S_COL_LOAD;
          end
        end

        // ====================================================================
        // ROW-MAJOR: for (i=0; i<64; i++) for (j=0; j<64; j++) matrix[i][j]
        // Access pattern: [0][0], [0][1], [0][2], ..., [0][63], [1][0], ...
        // ====================================================================
        W_ROW: begin
          if (start_row) begin 
            $display("[CPU-FINAL] Starting ROW-MAJOR: for i, for j");
            i<=0; j<=0; st<=S_ROW_LOAD; 
          end
        end
        
        S_ROW_LOAD: if (req_ready) begin 
          req_valid<=1; req_write<=0; req_addr<=addr_plus; 
          // Debug first few
          if (i < 2 && j < 4) 
            $display("[ROW-DBG] i=%0d, j=%0d, addr=0x%h", i, j, addr_plus);
          st<=S_ROW_MUL; 
        end
        
        S_ROW_MUL: if (resp_valid) begin 
          loaded<=resp_rdata; st<=S_ROW_STORE; 
        end
        
        S_ROW_STORE: if (req_ready) begin 
          req_valid<=1; req_write<=1; req_addr<=addr_plus; req_wdata<=doubled; st<=S_ROW_ADV; 
        end
        
        S_ROW_ADV: if (resp_valid) begin
          // j is INNER (0→63, fast)
          // i is OUTER (0→63, slow)
          
          if (jeq63) begin          // Inner loop done (j reached 63)
            j <= 0;                 // Reset inner
            if (ieq63) begin        // Outer also done
              row_done <= 1'b1; 
              all_done <= 1'b1; 
              $display("[CPU-FINAL] ROW done: accessed [i][j] with j inner, i outer");
              st <= S_DONE; 
            end else begin          // Continue outer loop
              i <= i_next;          // Increment i (outer)
              st <= S_ROW_LOAD;
            end
          end else begin            // Continue inner loop
            j <= j_next;            // Increment j (inner)
            st <= S_ROW_LOAD;
          end
        end

        S_DONE: ;
        default: st<=W_INIT;
      endcase
    end
  end
endmodule