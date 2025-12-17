`ifndef EQ_ALU_V
`define EQ_ALU_V
`include "alu_gates_64.v"

// y = (a == b)
module eqN #(parameter N=32)(input [N-1:0] a, input [N-1:0] b, output y);
  wire [N-1:0] x;
  v_xor2 #(N) x0(.a(a), .b(b), .y(x));
  assign y = ~(|x);  // NOR-reduce via OR then invert (gate-level OK)
endmodule
`endif