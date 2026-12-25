(* blackbox *) module lvram_ic_tag (
  input clk0,
  input csb0,
  input web0,
  input [7:0] wmask0,
  input [5:0] addr0,
  input [223:0] din0,
  output [223:0] dout0
);
endmodule

(* blackbox *) module lvram_dc_tag (
  input clk0,
  input csb0,
  input web0,
  input [3:0] wmask0,
  input [5:0] addr0,
  input [79:0] din0,
  output [79:0] dout0
);
endmodule

(* blackbox *) module lvram_dc_dat (
  input clk0,
  input csb0,
  input web0,
  input [15:0] wmask0,
  input [7:0] addr0,
  input [127:0] din0,
  output [127:0] dout0
);
endmodule

(* blackbox *) module lvram_stlb (
  input clk0,
  input csb0,
  input web0,
  input [3:0] wmask0,
  input [6:0] addr0,
  input [279:0] din0,
  output [279:0] dout0
);
endmodule

(* blackbox *) module lvram_btb (
  input clk0,
  input csb0,
  input [8:0] addr0,
  input [58:0] din0,
  input clk1,
  input csb1,
  input [8:0] addr1,
  output [58:0] dout1
);
endmodule

(* blackbox *) module lvram_bht (
  input clk0,
  input csb0,
  input [3:0] wmask0,
  input [10:0] addr0,
  input [7:0] din0,
  input clk1,
  input csb1,
  input [10:0] addr1,
  output [7:0] dout1
);
endmodule

(* blackbox *) module lvram_tage (
  input clk0,
  input csb0,
  input [8:0] addr0,
  input [15:0] din0,
  input clk1,
  input csb1,
  input [8:0] addr1,
  output [15:0] dout1
);
endmodule

