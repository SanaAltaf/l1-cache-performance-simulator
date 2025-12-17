`include "alu_gates_64.v"
`include "addr_alu.v"
`include "eq_alu.v"

module cpu_matrix_driver #(
  parameter ADDR_W=32, N=64  // Changed from 32 to 64
)(
  input  wire              clk, rst,

  // NEW: phase start handshakes (assert high to begin each phase)
  input  wire              start_init,
  input  wire              start_col,
  input  wire              start_row,

  // cache req/resp
  output reg               req_valid,
  output reg               req_write,
  output reg  [ADDR_W-1:0] req_addr,
  output reg  [31:0]       req_wdata,
  input  wire              req_ready,
  input  wire              resp_valid,
  input  wire [31:0]       resp_rdata,

  // phase done pulses (1 cycle)
  output reg               init_done,
  output reg               col_done,
  output reg               row_done,
  output reg               all_done
);
  localparam BASE = 32'h0000_0000;

  // indices - now need 7 bits for 0-63
  reg [6:0] i, j;

  // address math: idx=(i<<6)+j ; byte=(idx<<2) ; addr=BASE+byte
  // Changed from shift-5 to shift-6 for 64 element rows
  wire [31:0] i_z = {25'd0,i};
  wire [31:0] j_z = {25'd0,j};
  wire [31:0] i_mul64, idx_sum, byte_off, addr_plus;
  shl6 #(32) SH6(.a(i_z), .y(i_mul64));  // Changed from shl5 to shl6
  wire co1, co2;
  add_rc #(32) A1(.a(i_mul64), .b(j_z), .cin(1'b0), .sum(idx_sum), .cout(co1));
  shl2 #(32) SH2(.a(idx_sum), .y(byte_off));
  add_rc #(32) A2(.a(byte_off), .b(BASE), .cin(1'b0), .sum(addr_plus), .cout(co2));

  // data op: ×2 via shift-left-1
  reg  [31:0] loaded;
  wire [31:0] doubled; shl1 #(32) SH1(.a(loaded), .y(doubled));

  // equality - now comparing to 63 instead of 31
  wire ieq63, jeq63; 
  eqN #(7) EQI(.a(i), .b(7'd63), .y(ieq63)); 
  eqN #(7) EQJ(.a(j), .b(7'd63), .y(jeq63));

  // small adders for i++, j++
  wire [6:0] i_next, j_next;
  add_rc #(7) AI(.a(i), .b(7'b0000001), .cin(1'b0), .sum(i_next), .cout(/*u*/));
  add_rc #(7) AJ(.a(j), .b(7'b0000001), .cin(1'b0), .sum(j_next), .cout(/*u*/));

  typedef enum logic [4:0] {
    W_INIT,           // wait for start_init
    S_INIT_STORE, S_INIT_ADV,
    W_COL,            // wait for start_col
    S_COL_LOAD, S_COL_MUL, S_COL_STORE, S_COL_ADV,
    W_ROW,            // wait for start_row
    S_ROW_LOAD, S_ROW_MUL, S_ROW_STORE, S_ROW_ADV,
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
      // defaults
      req_valid<=0;
      init_done<=0; col_done<=0; row_done<=0; all_done<=0;

      case (st)
        // --- INIT: wait for GO, then run init stores ---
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

        // --- COLUMN: wait for GO, then run col-major ---
        W_COL: begin
          if (start_col) begin i<=0; j<=0; st<=S_COL_LOAD; end
        end
        S_COL_LOAD:  if (req_ready) begin req_valid<=1; req_write<=0; req_addr<=addr_plus; st<=S_COL_MUL; end
        S_COL_MUL:   if (resp_valid) begin loaded<=resp_rdata; st<=S_COL_STORE; end
        S_COL_STORE: if (req_ready) begin req_valid<=1; req_write<=1; req_addr<=addr_plus; req_wdata<=doubled; st<=S_COL_ADV; end
        S_COL_ADV:   if (resp_valid) begin
          if (ieq63) begin
            i<=0;
            if (jeq63) begin j<=0; col_done<=1'b1; st<=W_ROW; end
            else begin j<=j_next; st<=S_COL_LOAD; end
          end else begin
            i<=i_next; st<=S_COL_LOAD;
          end
        end

        // --- ROW: wait for GO, then run row-major ---
        W_ROW: begin
          if (start_row) begin i<=0; j<=0; st<=S_ROW_LOAD; end
        end
        S_ROW_LOAD:  if (req_ready) begin req_valid<=1; req_write<=0; req_addr<=addr_plus; st<=S_ROW_MUL; end
        S_ROW_MUL:   if (resp_valid) begin loaded<=resp_rdata; st<=S_ROW_STORE; end
        S_ROW_STORE: if (req_ready) begin req_valid<=1; req_write<=1; req_addr<=addr_plus; req_wdata<=doubled; st<=S_ROW_ADV; end
        S_ROW_ADV:   if (resp_valid) begin
          if (jeq63) begin
            j<=0;
            if (ieq63) begin row_done<=1'b1; all_done<=1'b1; st<=S_DONE; end
            else begin i<=i_next; st<=S_ROW_LOAD; end
          end else begin
            j<=j_next; st<=S_ROW_LOAD;
          end
        end

        S_DONE: ; // hold
        default: st<=W_INIT;
      endcase
    end
  end
endmodule
