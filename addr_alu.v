`ifndef ADDR_ALU_V
`define ADDR_ALU_V
`include "alu_gates_64.v"

// zero low N bits (alignment) by wiring mask
module align_low #(parameter W=32, parameter N=6)(
  input  [W-1:0] a,
  output [W-1:0] y
);
  assign y = { a[W-1:N], {N{1'b0}} };
endmodule

// add 8 (for 64-bit bus beat stepping)
module add8 #(parameter W=32)(
  input  [W-1:0] a,
  output [W-1:0] y
);
  // constant 8
  wire [W-1:0] eight;
  genvar i; generate
    for (i=0;i<W;i=i+1) begin: G
      assign eight[i] = (i==3) ? 1'b1 : 1'b0; // 8 = 000...01000
    end
  endgenerate
  wire cout_unused;
  add_rc #(W) u_add(.a(a), .b(eight), .cin(1'b0), .sum(y), .cout(cout_unused));
endmodule

// add (a + b) via ripple adder (used for base + offset)
module addN #(parameter W=32)(
  input  [W-1:0] a,
  input  [W-1:0] b,
  output [W-1:0] y
);
  wire cout_unused;
  add_rc #(W) u_add(.a(a), .b(b), .cin(1'b0), .sum(y), .cout(cout_unused));
endmodule

`endif
