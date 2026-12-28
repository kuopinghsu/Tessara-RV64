// ============================================================================
// Copyright 2026 Kuoping Hsu
// SPDX-License-Identifier: Apache-2.0
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
// ============================================================================
// tb_soc : test of lv_soc without a board
//
// The boot program runs, a debugger halts the core over JTAG, reads registers and memory, sets
// breakpoints, steps through a program and resets the system, and a program is loaded and started,
// over the UART and with lv_soc_load.  Runs in the simulator of Vivado (make sim).
//
// The DDR4 with its controller is a simple AXI memory that answers after LAT cycles and stops now
// and then.
//
//   +prog=file, +bytes=n   program for DDR4: a file with the bytes as hexadecimal numbers, and how
//                          many
//   +part=n                1 debugger, 2 UART, 3 and 4 resets, 5 loader, 6 breakpoints and single
//                          steps with sim/debug.S; they do not depend on each other and can run at
//                          the same time
// ============================================================================
`timescale 1ns / 1ps
module tb_soc;
  import lv_soc_pkg::*;
  localparam int unsigned MHZ = `TB_MHZ;
  localparam realtime T = 1000.0 / MHZ;
  localparam int unsigned BIT = 16;  // cycles per bit: the baud rate generator runs with the full clock
  localparam int unsigned LAT = 30;

  logic clk = 0, por_n = 0;
  always #(T / 2) clk = ~clk;
  logic ddr_ready = 0, rxd = 1, txd, tck = 0, tms = 1, tdi = 0, trst_n = 1, tdo, tdo_oe, running, off, fail;
  axi_req_t req;
  axi_rsp_t rsp;
  ld_req_t lq = '0;
  ld_rsp_t ls;
  lv_soc #(
      .MHZ(MHZ),
      .UART_BASE(MHZ * 1_000_000)
  ) dut (
      .clk, .por_n, .ddr_ready, .ddr_req(req), .ddr_rsp(rsp), .ld_req(lq), .ld_rsp(ls), .uart_rxd(rxd), .uart_txd(txd), .jtag_tck(tck), .jtag_tms(tms),
      .jtag_tdi(tdi), .jtag_trst_n(trst_n), .jtag_tdo(tdo), .jtag_tdo_oe(tdo_oe), .running, .off, .fail);

  // ------------------------------------------------------------ memory
  logic [127:0] mem[logic [25:0]];
  ax_t rq[$], wq[$];
  longint due[$];
  logic [3:0] bq[$];
  longint cyc = 0;
  int beat = 0, wbeat = 0, nrd = 0, nwr = 0;
  function automatic logic [25:0] word(input ax_t x, input int b);
    logic [39:0] n;
    n = x.addr + 40'(16 * b);
    if (x.burst == 2'b10) n = {x.addr[39:6], n[5:4], 4'd0};
    return n[29:4];
  endfunction
  function automatic logic [127:0] peek(input logic [25:0] w);
    return mem.exists(w) ? mem[w] : {4{32'hdeadbeef}};
  endfunction
  initial rsp = '0;
  always @(posedge clk) begin
    logic st;
    st = $urandom_range(7) == 0;
    cyc <= cyc + 1;
    if (rsp.arready && req.arvalid) begin
      rq.push_back(req.ar);
      due.push_back(cyc + LAT);
      nrd++;
    end
    if (rsp.awready && req.awvalid) begin
      wq.push_back(req.aw);
      nwr++;
    end
    if (rsp.bvalid && req.bready) rsp.bvalid <= 1'b0;
    if (rsp.wready && req.wvalid) begin
      logic [127:0] d;
      d = peek(word(wq[0], wbeat));
      for (int i = 0; i < 16; i++) if (req.w.strb[i]) d[i*8+:8] = req.w.data[i*8+:8];
      mem[word(wq[0], wbeat)] = d;
      wbeat++;
      if (req.w.last != (wbeat == wq[0].len + 1)) $fatal(1, "wlast does not match awlen");
      if (req.w.last) begin
        bq.push_back(wq[0].id);
        void'(wq.pop_front());
        wbeat = 0;
      end
    end
    if ((!rsp.bvalid || req.bready) && bq.size() != 0) begin
      rsp.bvalid <= 1'b1;
      rsp.b      <= '{id: bq.pop_front(), resp: 2'b00};
    end
    if (rsp.rvalid && req.rready) begin
      rsp.rvalid <= 1'b0;
      beat++;
      if (rsp.r.last) begin
        void'(rq.pop_front());
        void'(due.pop_front());
        beat = 0;
      end
    end
    if ((!rsp.rvalid || req.rready) && rq.size() != 0 && due[0] <= cyc && !st) begin
      rsp.rvalid <= 1'b1;
      rsp.r      <= '{data: peek(word(rq[0], beat)), id: rq[0].id, resp: 2'b00, last: beat == rq[0].len};
    end
    rsp.arready <= rq.size() < 8 && !st;
    rsp.awready <= wq.size() < 4 && !st;
    rsp.wready  <= wq.size() != 0;
  end

  logic [7:0] prog[0:262143];  // the program

  // ------------------------------------------------------------ UART
  string line = "", text = "";
  initial
    forever begin
      logic [7:0] c;
      @(negedge txd);
      repeat (BIT / 2) @(posedge clk);
      if (!txd) begin
        for (int i = 0; i < 8; i++) begin
          repeat (BIT) @(posedge clk);
          c[i] = txd;
        end
        repeat (BIT) @(posedge clk);
        if (!txd) $fatal(1, "UART: no stop bit");
        if (c == "\n") begin
          $display("[%0d] %s", cyc, line);
          text = {text, line, "\n"};
          line = "";
        end else if (c != 8'h0d) line = {line, string'(c)};
      end
    end
  task automatic send(input logic [7:0] c);
    rxd = 0;
    repeat (BIT) @(posedge clk);
    for (int i = 0; i < 8; i++) begin
      rxd = c[i];
      repeat (BIT) @(posedge clk);
    end
    rxd = 1;
    repeat (BIT) @(posedge clk);
  endtask
  task automatic send_n(input logic [63:0] v, input int n);
    for (int i = 0; i < n; i++) send(v[i*8+:8]);
  endtask
  function automatic bit has(input string s);
    for (int i = 0; i + s.len() <= text.len(); i++) if (text.substr(i, i + s.len() - 1) == s) return 1;
    return 0;
  endfunction
  task automatic expect_text(input string s, input int limit);
    longint t;
    t = cyc;
    while (!has(s)) begin
      repeat (100) @(posedge clk);
      if (cyc - t > limit) $fatal(1, "no \"%s\" from the UART after %0d cycles; last line: %s", s, limit, line);
    end
    text = "";
  endtask

  // ------------------------------------------------------------ JTAG, TCK with a twentieth of clk; the shortest phase of TCK is
  // a little more than 4 clk
  int th = 10;
  task automatic jclk(input logic m, input logic d, output logic q);
    tms = m;
    tdi = d;
    repeat (th) @(posedge clk);
    q   = tdo;
    tck = 1;
    repeat (th) @(posedge clk);
    tck = 0;
  endtask
  task automatic scan(input logic ir, input logic [40:0] d, input int n, output logic [40:0] q);
    logic x;
    q = '0;
    jclk(1, 0, x);
    if (ir) jclk(1, 0, x);
    jclk(0, 0, x);
    jclk(0, 0, x);
    for (int i = 0; i < n; i++) jclk(i == n - 1, d[i], q[i]);
    jclk(1, 0, x);
    jclk(0, 0, x);
  endtask
  task automatic dmi(input logic [1:0] op, input logic [6:0] a, input logic [31:0] d, output logic [31:0] q);
    logic [40:0] r;
    scan(0, {a, d, op}, 41, r);
    repeat (40) @(posedge clk);
    scan(0, '0, 41, r);
    q = r[33:2];
  endtask
  task automatic dmi_wr(input logic [6:0] a, input logic [31:0] d);
    logic [31:0] x;
    dmi(2'd2, a, d, x);
  endtask
  task automatic abstract_cmd(input logic [31:0] c);
    logic [31:0] x;
    dmi_wr(7'h17, c);
    repeat (400) @(posedge clk);
    dmi(2'd1, 7'h16, 0, x);
    if (x[12] || x[10:8] != 0) $fatal(1, "JTAG: abstract command %h: abstractcs %h", c, x);
  endtask
  task automatic halt();
    logic [31:0] x;
    dmi_wr(7'h10, 32'h8000_0001);
    for (int i = 0; i < 20; i++) begin
      dmi(2'd1, 7'h11, 0, x);
      if (x[9]) break;
    end
    if (!x[9]) $fatal(1, "JTAG: the core does not halt, dmstatus %h", x);
  endtask

  // ---- the same with scans that overlap: each one brings the result of the one before
  task automatic dm(input logic [1:0] op, input logic [6:0] a, input logic [31:0] d, output logic [31:0] q);
    logic [40:0] r;
    scan(0, {a, d, op}, 41, r);
    if (r[1:0] != 0) $fatal(1, "JTAG: status %0d of an access to the debug module", r[1:0]);
    q = r[33:2];
  endtask
  // a register of the core: number of a CSR, 0x1000 + x
  task automatic reg_rd(input logic [15:0] n, output logic [63:0] v);
    logic [31:0] x;
    dm(2, 7'h17, {16'h0032, n}, x);
    dm(1, 7'h16, 0, x);
    dm(1, 7'h04, 0, x);
    if (x[12] || x[10:8] != 0) $fatal(1, "JTAG: read of register %h: abstractcs %h", n, x);
    dm(1, 7'h05, 0, x);
    v[31:0] = x;
    dm(0, 0, 0, x);
    v[63:32] = x;
  endtask
  task automatic reg_wr(input logic [15:0] n, input logic [63:0] v, input logic pb = 0);  // pb: then the program buffer
    logic [31:0] x;
    dm(2, 7'h04, v[31:0], x);
    dm(2, 7'h05, v[63:32], x);
    dm(2, 7'h17, {13'h0006, pb, 2'b11, n}, x);
    dm(1, 7'h16, 0, x);
    dm(0, 0, 0, x);
    if (x[12] || x[10:8] != 0) $fatal(1, "JTAG: write of register %h: abstractcs %h", n, x);
  endtask
  task automatic expect_reg(input string s, input logic [15:0] n, input logic [63:0] want);
    logic [63:0] v;
    reg_rd(n, v);
    if (v != want) $fatal(1, "JTAG: %s is %h instead of %h", s, v, want);
  endtask
  // let the core run until it halts again: at which address, and why (1 ebreak, 3 request, 4 single step)
  localparam logic [15:0] DCSR = 16'h07b0, DPC = 16'h07b1;
  task automatic run_to(input string s, input logic [63:0] pc, input int cause);
    logic [31:0] x;
    logic [63:0] v;
    dm(2, 7'h10, 32'h4000_0001, x);
    dm(1, 7'h11, 0, x);
    for (int i = 0; i < 20; i++) begin
      dm(1, 7'h11, 0, x);
      if (x[17] && x[9]) break;
    end
    if (!x[17] || !x[9]) $fatal(1, "JTAG: %s: the core does not halt, dmstatus %h", s, x);
    expect_reg({"dpc at ", s}, DPC, pc);
    reg_rd(DCSR, v);
    if (v[8:6] != 3'(cause)) $fatal(1, "JTAG: %s: halted with cause %0d instead of %0d", s, v[8:6], cause);
  endtask
  // memory: x8 has the address, x9 the data; fence.i makes the core fetch a changed instruction
  task automatic poke(input logic [63:0] a, input logic [63:0] d, input logic [31:0] store);
    logic [31:0] x;
    dm(2, 7'h20, store, x);
    dm(2, 7'h21, 32'h0000_100f, x);
    dm(2, 7'h22, 32'h0010_0073, x);
    reg_wr(16'h1009, d);
    reg_wr(16'h1008, a, 1);
  endtask
  localparam logic [31:0] SH = 32'h0094_1023, SW = 32'h0094_2023;  // sh x9, 0(x8)   sw x9, 0(x8)
  // a breakpoint is a c.ebreak in the first half of an instruction, as from GDB and OpenOCD
  task automatic set_bp(input logic [63:0] a);
    poke(a, 64'h9002, SH);
  endtask
  task automatic clear_bp(input logic [63:0] a);
    poke(a, {48'd0, prog[a[17:0]+1], prog[a[17:0]]}, SH);
  endtask
  function automatic logic [63:0] prog_d(input int i);
    logic [63:0] d;
    for (int j = 0; j < 8; j++) d[j*8+:8] = prog[i+j];
    return d;
  endfunction

  // ------------------------------------------------------------ the port of the JTAG to AXI bridge
  task automatic ld_write(input logic [31:0] a, input logic [63:0] d[$], input logic [1:0] resp);
    lq.awvalid <= 1;
    lq.awaddr  <= a;
    lq.awlen   <= 8'(d.size() - 1);
    do @(posedge clk); while (!ls.awready);
    lq.awvalid <= 0;
    foreach (d[i]) begin
      if ($urandom_range(3) == 0) repeat (3) @(posedge clk);
      lq.wvalid <= 1;
      lq.wdata  <= d[i];
      lq.wstrb  <= '1;
      lq.wlast  <= i == d.size() - 1;
      do @(posedge clk); while (!ls.wready);
      lq.wvalid <= 0;
    end
    lq.bready <= 1;
    do @(posedge clk); while (!ls.bvalid);
    lq.bready <= 0;
    if (ls.bresp != resp) $fatal(1, "loader: write to %h answered with %0d", a, ls.bresp);
  endtask
  task automatic ld_read(input logic [31:0] a, input int n, output logic [63:0] d[$]);
    d = {};
    lq.arvalid <= 1;
    lq.araddr  <= a;
    lq.arlen   <= 8'(n - 1);
    do @(posedge clk); while (!ls.arready);
    lq.arvalid <= 0;
    lq.rready  <= 1;
    while (d.size() < n) begin
      @(posedge clk);
      if (ls.rvalid) begin
        d.push_back(ls.rdata);
        if (ls.rlast != (d.size() == n)) $fatal(1, "loader: rlast");
      end
    end
    lq.rready <= 0;
  endtask
  task automatic wait_end(input int limit);
    longint t;
    t = cyc;
    while (!off) begin
      @(posedge clk);
      if (cyc - t > limit) $fatal(1, "the program does not end; last line: %s", line);
    end
    repeat (20) @(posedge clk);
    if (fail) $fatal(1, "the program reports an error");
    if (!has("self test passed")) $fatal(1, "the self test did not pass");
  endtask

  // ------------------------------------------------------------ test
  string file;
  int bytes, part;
  logic [40:0] q;
  logic [31:0] lo, hi;
  logic x;
  logic [15:0] s1, s2;
  logic [63:0] v[$];
  string con;
  int n;
  // the program into the memory without the help of the system, from byte i on
  task automatic preload(input int i);
    for (; i < bytes; i++) begin
      logic [127:0] m;
      m = peek(26'(i / 16));
      m[i%16*8+:8] = prog[i];
      mem[26'(i/16)] = m;
    end
  endtask
  // the memory as the core sees it, with the debugger
  task automatic core_mem(input logic [63:0] a, input logic [63:0] want);
    dmi_wr(7'h10, 32'h0000_0001);
    halt();
    dmi_wr(7'h20, 32'h0004_3483);  // ld x9, 0(x8)
    dmi_wr(7'h21, 32'h0010_0073);
    dmi_wr(7'h04, a[31:0]);
    dmi_wr(7'h05, a[63:32]);
    abstract_cmd(32'h0037_1008);  // x8 = a, then the program buffer
    abstract_cmd(32'h0032_1009);  // x9
    dmi(2'd1, 7'h04, 0, lo);
    dmi(2'd1, 7'h05, 0, hi);
    if ({hi, lo} != want) $fatal(1, "JTAG: %h at %h instead of %h", {hi, lo}, a, want);
  endtask
  // the commands of the boot program
  task automatic cmd(input string c, input logic [63:0] a, input logic [63:0] b, input int n);
    send(c[0]);
    send_n(a, 8);
    send_n(b, n);
  endtask
  task automatic load(input int at, input int n);
    s1 = 1;
    s2 = 0;
    cmd("L", 64'h8000_0000 + 64'(at), 64'(n), 4);
    for (int i = at; i < at + n; i++) begin
      send(prog[i]);
      s1 += 16'(prog[i]);
      s2 += s1;
    end
    expect_text($sformatf("K%h%h", s2, s1), 50000);
  endtask

  initial begin
    if (!$value$plusargs("prog=%s", file) || !$value$plusargs("bytes=%d", bytes) || !$value$plusargs("part=%d", part)) $fatal(1, "+prog=, +bytes= or +part= is missing");
    $readmemh(file, prog, 0, bytes - 1);
    // Contents of the memory from before the start, the check of the boot program does not change them.  Later the memory cannot
    // be changed here, the core may have it in its cache.  Only the beginning comes over the UART, the rest would take long.
    if (part == 2) preload(256);
    if (part >= 5) preload(0);
    for (int i = 0; i < 8; i++) mem[26'h100_0000+i] = '1;
    repeat (20) @(posedge clk);
    por_n = 1;
    repeat (3000) @(posedge clk);
    ddr_ready = 1;

    // ---- the boot program
    expect_text($sformatf("%0d-issue core, %0d MHz", lv_pkg::DW, MHZ), 60000);
    expect_text("1024 MiB ok", 60000);
    expect_text("waiting for a program", 20000);

    // ---- the JTAG port: the instruction register keeps the access to the debug module from here on
    for (int i = 0; i < 6; i++) jclk(1, 0, x);
    jclk(0, 0, x);
    scan(0, '0, 32, q);
    if (q[31:0] != 32'h1646_4001) $fatal(1, "JTAG: IDCODE %h", q[31:0]);
    scan(1, 41'h11, 5, q);

    // ---- a debugger while the boot program waits
    if (part == 1) begin
      dmi_wr(7'h10, 32'h0000_0001);
      halt();
      abstract_cmd(32'h0032_07b1);  // dpc
      dmi(2'd1, 7'h04, 0, lo);
      dmi(2'd1, 7'h05, 0, hi);
      $display("[%0d] JTAG: IDCODE ok, halted at %h%h", cyc, hi, lo);
      if ({hi, lo[31:15]} != {32'd0, 17'h18000}) $fatal(1, "JTAG: this is not the boot program");
      core_mem(64'h0010_1000, {32'(MHZ), 32'd1});
      $display("[%0d] JTAG: memory access ok", cyc);
      // reset of the system: the boot program starts again
      dmi_wr(7'h10, 32'h0000_0003);
      if (running) $fatal(1, "JTAG: ndmreset does not reset the core");
      dmi_wr(7'h10, 32'h0000_0001);
      expect_text("1024 MiB ok", 60000);
      expect_text("waiting for a program", 20000);
    end

    // ---- a debugger with breakpoints and single steps in a program of its own, sim/debug.S
    if (part == 6) begin
      logic [63:0] loop, seq, after, trap, pc;
      loop  = prog_d(8);
      seq   = prog_d(16);
      after = prog_d(24);
      trap  = prog_d(32);
      n     = int'(prog_d(40));
      th    = 6;
      dmi_wr(7'h10, 32'h0000_0001);
      halt();
      reg_rd(DCSR, pc);
      if (pc[8:6] != 3) $fatal(1, "JTAG: halted with cause %0d instead of 3", pc[8:6]);
      reg_wr(DPC, 64'h8000_0000);
      reg_wr(DCSR, 64'h0000_8003);  // ebreak in machine mode halts; machine mode

      // in a loop: stop, step over the breakpoint, stop again in the next turn
      set_bp(loop);
      run_to("the breakpoint", loop, 1);
      expect_reg("a0", 16'h100a, 0);
      expect_reg("a1", 16'h100b, 4);
      clear_bp(loop);
      reg_wr(DCSR, 64'h0000_8007);  // with single step
      run_to("the step from the breakpoint", loop + 4, 4);
      expect_reg("a0", 16'h100a, 3);
      reg_wr(DCSR, 64'h0000_8003);
      set_bp(loop);
      run_to("the breakpoint, second turn", loop, 1);
      expect_reg("a0", 16'h100a, 3);
      expect_reg("a1", 16'h100b, 3);
      // without it the loop runs to its end
      clear_bp(loop);
      set_bp(seq);
      run_to("the breakpoint behind the loop", seq, 1);
      expect_reg("a0", 16'h100a, 12);
      expect_reg("a1", 16'h100b, 0);
      expect_reg("mcause", 16'h0342, 0);  // a breakpoint is no exception for the program
      clear_bp(seq);
      $display("[%0d] JTAG: breakpoints ok", cyc);

      // instruction for instruction, at first with an interrupt pending
      poke(64'h0200_0000, 1, SW);
      expect_reg("mip", 16'h0344, 8);
      reg_wr(DCSR, 64'h0000_8007);
      for (int i = 0; i < n; i++) begin
        if (i == 4) poke(64'h0200_0000, 0, SW);
        pc = prog_d(48 + 8 * i);
        run_to($sformatf("step %0d", i + 1), pc, 4);
        if (pc == trap) expect_reg("mcause", 16'h0342, 11);
      end
      expect_reg("t2", 16'h1007, 7);
      expect_reg("t3", 16'h101c, 56);
      expect_reg("t4", 16'h101d, 8);
      expect_reg("t5", 16'h101e, 113);
      $display("[%0d] JTAG: %0d single steps ok", cyc, n);

      // at an instruction of 16 bits; then the program runs to its end
      reg_wr(DCSR, 64'h0000_8003);
      set_bp(after + 2);
      run_to("the breakpoint at 16 bits", after + 2, 1);
      clear_bp(after + 2);
      reg_wr(16'h100c, 41);
      reg_wr(DCSR, 64'h0000_8007);
      run_to("the step of 16 bits", after + 4, 4);
      expect_reg("a2", 16'h100c, 42);
      reg_wr(DCSR, 64'h0000_8003);
      dm(2, 7'h10, 32'h4000_0001, lo);
      for (int i = 0; i < 2000 && !off; i++) @(posedge clk);
      if (!off || fail) $fatal(1, "JTAG: the program does not end after the last breakpoint");
      $display("[%0d] JTAG: the program has ended", cyc);
    end

    // ---- a program over the UART, every command as soon as the answer to the one before is there
    if (part == 2) begin
      load(0, 100);
      load(100, 1);
      load(101, 155);
      cmd("Z", 64'h9000_0003, 64'd9, 8);
      expect_text("K", 50000);
      $display("[%0d] UART: loaded", cyc);
      cmd("G", 64'h8000_0000, 64'h0, 8);
      wait_end(3000000);
      core_mem(64'h9000_0000, 64'h0000_0000_00ff_ffff);
      core_mem(64'h9000_0008, 64'hffff_ffff_0000_0000);
      $display("[%0d] UART: zeros ok", cyc);
    end

    // ---- resets of the core while it uses the bus: no transfer may be lost or left over
    if (part == 3 || part == 4) begin
      dmi_wr(7'h10, 32'h0000_0001);
      for (int i = part - 3; i < 12; i += 2) begin
        text = "";
        dmi_wr(7'h10, 32'h0000_0003);
        dmi_wr(7'h10, 32'h0000_0001);
        if (rq.size() != 0 || wq.size() != 0) $fatal(1, "transfers left over from before the reset");
        repeat (9000 + 1777 * i + $urandom_range(400)) @(posedge clk);
      end
      text = "";
      dmi_wr(7'h10, 32'h0000_0003);
      dmi_wr(7'h10, 32'h0000_0001);
      expect_text("1024 MiB ok", 60000);
      $display("[%0d] resets ok", cyc);
    end

    // ---- the same program with the loader, while another one uses the memory
    if (part == 5) begin
      v = '{64'd1, 64'd2};
      ld_write(32'h8000_0000, v, 2'b11);  // not without hold
      cmd("G", 64'h8000_0000, 64'h0, 8);
      expect_text("atomic: ok", 600000);
      repeat (20000) @(posedge clk);
      v = '{64'd1};
      ld_write(32'h0, v, 2'b00);
      for (int i = 0; i < 32; i++) mem[26'(i)] = '1;
      for (int i = 0; i < bytes; i += 8 * v.size()) begin
        v = {};
        n = (i == 0) ? 3 : 32;  // the second burst does not start with a multiple of 16
        for (int k = 0; k < n && i + 8 * k < bytes; k++) begin
          logic [63:0] d;
          for (int j = 0; j < 8; j++) d[j*8+:8] = (i + 8 * k + j < bytes) ? prog[i+8*k+j] : 8'd0;
          v.push_back(d);
        end
        ld_write(32'h8000_0000 + i, v, 2'b00);
      end
      for (int i = 0; i < bytes; i++) if (mem[26'(i/16)][i%16*8+:8] != prog[i]) $fatal(1, "loader: byte %0d is wrong", i);
      $display("[%0d] loader: %0d bytes loaded", cyc, bytes);
      v = '{64'h8000_0000, 64'h1234, 64'h9000_0008, 64'd100};  // start, a1, zeros
      ld_write(32'h8, v, 2'b00);
      ld_read(32'h8, 4, v);
      if (v[0] != 64'h8000_0000 || v[3] != 64'd100) $fatal(1, "loader: registers %h %h", v[0], v[3]);
      text = "";
      v = '{64'd0};
      ld_write(32'h0, v, 2'b00);
      expect_text("start 0000000080000000", 60000);
      wait_end(3000000);
      con = "";
      do begin
        ld_read(32'h1000, 64, v);
        foreach (v[i]) if (v[i][8]) con = {con, string'(v[i][7:0])};
      end while (v[63][8]);
      text = con;
      if (!has("self test passed") || !has("Tessara")) $fatal(1, "loader: the console has %0d characters: %s", con.len(), con);
      ld_read(32'h0, 1, v);
      if (v[0][4:0] != 5'b01100) $fatal(1, "loader: status %b", v[0][4:0]);
      ld_read(32'h8, 1, v);
      if (v[0] != 0) $fatal(1, "loader: the start address is still there");
      core_mem(64'h9000_0000, '1);
      core_mem(64'h9000_0008, '0);
      core_mem(64'h9000_0060, '0);
      core_mem(64'h9000_0068, 64'hffff_ffff_0000_0000);
      $display("[%0d] loader: program started, console and status ok", cyc);
    end

    $display("PASS: part %0d, %0d issues, %0d cycles, %0d reads and %0d writes of the memory", part, lv_pkg::DW, cyc, nrd, nwr);
    $finish;
  end
endmodule
