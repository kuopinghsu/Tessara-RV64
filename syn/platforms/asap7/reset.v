// The ASAP7 set/reset flop has an inverting output. Tie the unused control high.
module \$_DFF_PN0_ (input D, C, R, output Q);
  wire qn;
  DFFASRHQNx1_ASAP7_75t_R flop (.D(D), .CLK(C), .RESETN(R), .SETN(1'b1), .QN(qn));
  \$_NOT_ invert (.A(qn), .Y(Q));
endmodule

module \$_DFF_PN1_ (input D, C, R, output Q);
  wire qn;
  DFFASRHQNx1_ASAP7_75t_R flop (.D(D), .CLK(C), .RESETN(1'b1), .SETN(R), .QN(qn));
  \$_NOT_ invert (.A(qn), .Y(Q));
endmodule
