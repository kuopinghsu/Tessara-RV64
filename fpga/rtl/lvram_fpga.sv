// ============================================================================
// The memories of lv_top for an FPGA: the names and pins of the OpenRAM macros, made of block RAM and LUT RAM
//
// lv_top expects the read data at the end of the cycle after the address, and only then (see lv_pkg).  A block RAM without its
// output register does exactly that, and so does LUT RAM with a register behind it.  The small and wide tag arrays are LUT RAM:
// in block RAM they would use an eighth of every block.  A group of bits with its own write enable is a memory of its own, because
// the byte enables of a block RAM fit only the data arrays of the caches.
// ============================================================================

// one read/write port.  D: words, W: bits, G: bits of a write enable, S: "block" or "distributed"
module lvram_1rw_fpga #(
    parameter int unsigned D = 64,
    parameter int unsigned W = 128,
    parameter int unsigned G = W,
    parameter S = "block"
) (
    input  logic                 clk,
    input  logic                 csb,
    input  logic                 web,
    input  logic [      W/G-1:0] wmask,
    input  logic [$clog2(D)-1:0] addr,
    input  logic [        W-1:0] din,
    output logic [        W-1:0] dout
);
  if (G == 8) begin : g_byte  // byte enables of the block RAM
    (* ram_style = S *) logic [W-1:0] mem[0:D-1];
    always_ff @(posedge clk)
      if (!csb) begin
        if (!web) begin
          for (int i = 0; i < W / G; i++) if (wmask[i]) mem[addr][i*G+:G] <= din[i*G+:G];
        end else dout <= mem[addr];
      end
  end else begin : g_group
    for (genvar i = 0; i < W / G; i++) begin : g_g
      (* ram_style = S *) logic [G-1:0] mem[0:D-1];
      always_ff @(posedge clk)
        if (!csb) begin
          if (!web) begin
            if (wmask[i]) mem[addr] <= din[i*G+:G];
          end else dout[i*G+:G] <= mem[addr];
        end
    end
  end
endmodule

// port 0 writes, port 1 reads; never the same word in one cycle
module lvram_1r1w_fpga #(
    parameter int unsigned D = 512,
    parameter int unsigned W = 16,
    parameter int unsigned G = W,
    parameter S = "block"
) (
    input  logic                 clk,
    input  logic                 csb0,
    input  logic [      W/G-1:0] wmask0,
    input  logic [$clog2(D)-1:0] addr0,
    input  logic [        W-1:0] din0,
    input  logic                 csb1,
    input  logic [$clog2(D)-1:0] addr1,
    output logic [        W-1:0] dout1
);
  for (genvar i = 0; i < W / G; i++) begin : g_g
    (* ram_style = S *) logic [G-1:0] mem[0:D-1];
    always_ff @(posedge clk) begin
      if (!csb0 && wmask0[i]) mem[addr0] <= din0[i*G+:G];
      if (!csb1) dout1[i*G+:G] <= mem[addr1];
    end
  end
endmodule

// ------------------------------------------------- the macros of syn/openram/macros.py
module lvram_ic_tag (
    input  logic         clk0,
    input  logic         csb0,
    input  logic         web0,
    input  logic [  7:0] wmask0,
    input  logic [  5:0] addr0,
    input  logic [223:0] din0,
    output logic [223:0] dout0
);
  lvram_1rw_fpga #(.D(64), .W(224), .G(28), .S("distributed")) u (
      .clk(clk0), .csb(csb0), .web(web0), .wmask(wmask0), .addr(addr0), .din(din0), .dout(dout0));
endmodule

module lvram_dc_tag (
    input  logic        clk0,
    input  logic        csb0,
    input  logic        web0,
    input  logic [ 3:0] wmask0,
    input  logic [ 5:0] addr0,
    input  logic [79:0] din0,
    output logic [79:0] dout0
);
  lvram_1rw_fpga #(.D(64), .W(80), .G(20), .S("distributed")) u (
      .clk(clk0), .csb(csb0), .web(web0), .wmask(wmask0), .addr(addr0), .din(din0), .dout(dout0));
endmodule

module lvram_dc_dat (
    input  logic         clk0,
    input  logic         csb0,
    input  logic         web0,
    input  logic [ 15:0] wmask0,
    input  logic [  7:0] addr0,
    input  logic [127:0] din0,
    output logic [127:0] dout0
);
  lvram_1rw_fpga #(.D(256), .W(128), .G(8)) u (
      .clk(clk0), .csb(csb0), .web(web0), .wmask(wmask0), .addr(addr0), .din(din0), .dout(dout0));
endmodule

module lvram_stlb (
    input  logic         clk0,
    input  logic         csb0,
    input  logic         web0,
    input  logic [  3:0] wmask0,
    input  logic [  6:0] addr0,
    input  logic [279:0] din0,
    output logic [279:0] dout0
);
  lvram_1rw_fpga #(.D(128), .W(280), .G(70)) u (
      .clk(clk0), .csb(csb0), .web(web0), .wmask(wmask0), .addr(addr0), .din(din0), .dout(dout0));
endmodule

module lvram_btb (
    input  logic        clk0,
    input  logic        csb0,
    input  logic [ 8:0] addr0,
    input  logic [58:0] din0,
    input  logic        clk1,
    input  logic        csb1,
    input  logic [ 8:0] addr1,
    output logic [58:0] dout1
);
  lvram_1r1w_fpga #(.D(512), .W(59)) u (
      .clk(clk0), .csb0, .wmask0(1'b1), .addr0, .din0, .csb1, .addr1, .dout1);
  wire unused = clk1;  // the same clock as clk0
endmodule

module lvram_bht (
    input  logic        clk0,
    input  logic        csb0,
    input  logic [ 3:0] wmask0,
    input  logic [10:0] addr0,
    input  logic [ 7:0] din0,
    input  logic        clk1,
    input  logic        csb1,
    input  logic [10:0] addr1,
    output logic [ 7:0] dout1
);
  lvram_1r1w_fpga #(.D(2048), .W(8), .G(2)) u (
      .clk(clk0), .csb0, .wmask0, .addr0, .din0, .csb1, .addr1, .dout1);
  wire unused = clk1;
endmodule

module lvram_tage (
    input  logic        clk0,
    input  logic        csb0,
    input  logic [ 8:0] addr0,
    input  logic [15:0] din0,
    input  logic        clk1,
    input  logic        csb1,
    input  logic [ 8:0] addr1,
    output logic [15:0] dout1
);
  lvram_1r1w_fpga #(.D(512), .W(16)) u (
      .clk(clk0), .csb0, .wmask0(1'b1), .addr0, .din0, .csb1, .addr1, .dout1);
  wire unused = clk1;
endmodule
