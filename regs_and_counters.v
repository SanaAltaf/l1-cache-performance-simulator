`ifndef REGS_CNTRS_V
`define REGS_CNTRS_V
`include "alu_gates.v"
`include "addr_alu.v"

// Register with synchronous clear and enable
module reg_en_clr #(parameter W=32)(
  input clk, input rst, input clr, input en,
  input  [W-1:0] d,
  output reg [W-1:0] q
);
  always @(posedge clk) begin
    if (rst) q <= {W{1'b0}};
    else if (clr) q <= {W{1'b0}};
    else if (en)  q <= d;
  end
endmodule

// q <- q + 1 when inc=1
module counter_inc1 #(parameter W=32)(
  input clk, input rst, input clr, input inc,
  output [W-1:0] q
);
  wire [W-1:0] next;
  wire cout_unused;
  add_rc #(W) a1(.a(q), .b({{W-1{1'b0}},1'b1}), .cin(1'b0), .sum(next), .cout(cout_unused));
  reg_en_clr #(W) r0(.clk(clk), .rst(rst), .clr(clr), .en(inc), .d(next), .q(q));
endmodule

// q <- q + 8 when inc8=1
module counter_inc8 #(parameter W=64)(
  input clk, input rst, input clr, input inc8,
  output [W-1:0] q
);
  wire [W-1:0] next;
  add8 #(W) a8(.a(q), .y(next));
  reg_en_clr #(W) r0(.clk(clk), .rst(rst), .clr(clr), .en(inc8), .d(next), .q(q));
endmodule
`endif