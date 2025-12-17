`ifndef ALU_GATES_V
`define ALU_GATES_V

// 1-bit gates (wrappers around primitives)
module g_inv (input a, output y); not (y, a); endmodule
module g_and2(input a,b, output y); and (y, a, b); endmodule
modul e g_or2 (input a,b, output y); or  (y, a, b); endmodule
module g_xor2(input a,b, output y); xor (y, a, b); endmodule

// 2:1 mux (1-bit): y = s ? d1 : d0
module g_mux2(input d0, input d1, input s, output y);
  wire ns, a, b;
  not (ns, s);
  and (a, d0, ns);
  and (b, d1, s);
  or  (y, a, b);
endmodule

// -------- Vector wrappers (instantiate the *g_* modules) --------
module v_inv #(parameter N=32)(input  [N-1:0] a, output [N-1:0] y);
  genvar i; generate
    for (i=0;i<N;i=i+1) begin: G
      g_inv u_inv(.a(a[i]), .y(y[i]));
    end
  endgenerate
endmodule

module v_and2 #(parameter N=32)(input [N-1:0] a,b, output [N-1:0] y);
  genvar i; generate
    for (i=0;i<N;i=i+1) begin: G
      g_and2 u_and(.a(a[i]), .b(b[i]), .y(y[i]));
    end
  endgenerate
endmodule

module v_or2  #(parameter N=32)(input [N-1:0] a,b, output [N-1:0] y);
  genvar i; generate
    for (i=0;i<N;i=i+1) begin: G
      g_or2 u_or(.a(a[i]), .b(b[i]), .y(y[i]));
    end
  endgenerate
endmodule

module v_xor2 #(parameter N=32)(input [N-1:0] a,b, output [N-1:0] y);
  genvar i; generate
    for (i=0;i<N;i=i+1) begin: G
      g_xor2 u_xor(.a(a[i]), .b(b[i]), .y(y[i]));
    end
  endgenerate
endmodule

// N-bit 2:1 mux
module v_mux2 #(parameter N=32)(input [N-1:0] d0,d1, input s, output [N-1:0] y);
  genvar i; generate
    for (i=0;i<N;i=i+1) begin: G
      g_mux2 u_mux(.d0(d0[i]), .d1(d1[i]), .s(s), .y(y[i]));
    end
  endgenerate
endmodule

// 1-bit full adder
module fa1(input a,b,cin, output sum, cout);
  wire axb, ab, axb_cin;
  xor (axb, a, b);
  xor (sum, axb, cin);
  and (ab, a, b);
  and (axb_cin, axb, cin);
  or  (cout, ab, axb_cin);
endmodule

// N-bit ripple-carry adder
module add_rc #(parameter N=32)(
  input  [N-1:0] a, b,
  input          cin,
  output [N-1:0] sum,
  output         cout
);
  wire [N:0] c; assign c[0] = cin; assign cout = c[N];
  genvar i; generate
    for (i=0;i<N;i=i+1) begin: G
      fa1 u_fa(.a(a[i]), .b(b[i]), .cin(c[i]), .sum(sum[i]), .cout(c[i+1]));
    end
  endgenerate
endmodule

// Increment by constant K (constant built at elaboration time)
module inc_const #(parameter N=32, parameter K=1)(
  input  [N-1:0] a,
  output [N-1:0] y
);
  wire [N-1:0] b;
  genvar i; generate
    for (i=0;i<N;i=i+1) begin: G
      assign b[i] = ((K >> i) & 1'b1);
    end
  endgenerate
  wire dummy_cout;
  add_rc #(N) u_add(.a(a), .b(b), .cin(1'b0), .sum(y), .cout(dummy_cout));
endmodule

// Left shift by 1 (pure wiring)
module shl1 #(parameter N=32)(input [N-1:0] a, output [N-1:0] y);
  genvar i; generate for (i=0;i<N-1;i=i+1) begin: G assign y[i+1] = a[i]; end endgenerate
  assign y[0] = 1'b0;
endmodule

// Left shift by 2
module shl2 #(parameter N=32)(input [N-1:0] a, output [N-1:0] y);
  genvar i; generate for (i=0;i<N-2;i=i+1) begin: G assign y[i+2] = a[i]; end endgenerate
  assign y[1:0] = 2'b00;
endmodule

// Left shift by 5 (×32)
module shl5 #(parameter N=32)(input [N-1:0] a, output [N-1:0] y);
  genvar i; generate for (i=0;i<N-5;i=i+1) begin: G assign y[i+5] = a[i]; end endgenerate
  assign y[4:0] = 5'b0;
endmodule

// Left shift by 6 (×64) - NEW for 64x64 matrices
module shl6 #(parameter N=32)(input [N-1:0] a, output [N-1:0] y);
  genvar i; generate for (i=0;i<N-6;i=i+1) begin: G assign y[i+6] = a[i]; end endgenerate
  assign y[5:0] = 6'b0;
endmodule

`endif
