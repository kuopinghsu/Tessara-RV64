// ============================================================================
// Instruction buffer: a circular queue of halfwords plus one record per fetch block.
// Up to 8 halfwords are pushed and up to two instructions (1-4 halfwords) are popped
// per cycle, across fetch blocks and across predicted-taken branches.
//
// The pop decides how far the read position moves and the next pop starts there, so this loop has no
// arithmetic: the four halfwords in view are marked by one-hot registers (win, rot) that only rotate, every
// halfword brings its valid bit and what the cut into instructions needs, and its address comes from
// the record of its block.  The number of halfwords (cnt) learns of a pop one cycle later (uq).
// ============================================================================
module lv_ibuf
  import lv_pkg::*;
(
    input logic clk,
    input logic rst_n,
    input logic flush,
    // push (F2)
    output logic push_rdy,
    output logic push_near,  // low: push_rdy is not going to be set in the next cycle either
    input logic push_v,
    input logic [127:0] push_data,
    input vpc_t push_pc,
    input  logic [2:0]      push_sel,     // late, one-hot: the block ends with the branch of way 1, of way 0, or at its end
    input logic [1:0][2:0] push_off,  // last halfword of these branches
    input bpmeta_t push_meta,
    input logic push_flt,
    input logic [4:0] push_cause,
    // pop (D)
    output logic [1:0] o_v,  // the second one only together with the first
    output logic [1:0][31:0] o_raw,
    output logic [1:0] o_is32,
    output vpc_t [1:0] o_pc,
    output logic [1:0] o_flt,
    output logic [1:0] o_flt2,  // fault belongs to second halfword
    output logic [1:0][4:0] o_cause,
    output logic [1:0] o_bogus,  // prediction marker inside the instruction
    output brinfo_t [1:0] o_bi,
    input logic o_rdy  // all valid ones are taken
);
  typedef struct packed {
    logic              one;             // an instruction that starts here ends here: 16 bits, or cut off by a fault or prediction
    logic flt;  // fetch fault
    logic bad;  // fault, or the first half of an instruction with a prediction marker
    logic last;  // predicted-taken branch ends here
    logic eob;  // last halfword of its block
    logic [2:0] off;  // position in the block
    logic [IBM_N-1:0] blk;  // record of the block, one-hot
    logic [15:0] d;
  } hw_t;
  localparam int unsigned HW = $bits(hw_t);
  hw_t     [ IB_N-1:0] q;  // last, flt, bad and eob are only set in valid entries
  logic    [ IB_N-1:0] val;
  logic    [ IB_N-1:0] win;  // the 4 entries at the read position
  logic    [      3:0] rot;  // ... which of the 4 banks holds the first one
  bpmeta_t             meta                                                       [0:IBM_N-1];
  logic    [      4:0] mcause                                                     [0:IBM_N-1];
  logic    [  VAW-1:4] mpc                                                        [0:IBM_N-1];
  logic    [ IB_W-1:0] tail;
  logic    [IBM_N-1:0] mtail;  // next record, one-hot
  logic    [   IB_W:0] cnt;  // halfwords, those popped in the last cycle included
  logic [4:0] u, uq;  // halfwords popped now, in the last cycle; one-hot
  logic [IBM_W:0] mcnt;  // blocks, those that ended in the last cycle included
  logic [    3:0] eq;  // ends of blocks popped in the last cycle

  // ------------------------------------------------------------------- push
  // The prediction is known late: everything is prepared for the three possible ends of the block.
  // All 8 halfwords are written, there is room for them; only those before the end become valid.
  logic [2:0] push_start, psel;
  logic [2:0][     3:0] pc3;
  logic [2:0][  IB_W:0] cn3;
  logic [2:0][IB_W-1:0] tl3;
  logic [IB_W:0] cnt_u, cnt_p;
  logic [IB_W-1:0] tail_p;
  logic le24, le28;
  assign push_start = push_pc[3:1];
  assign psel       = push_flt ? 3'b001 : push_sel;
  always_comb begin
    pc3[0] = push_flt ? 4'd1 : 4'd8 - {1'b0, push_start};
    for (int w = 0; w < 2; w++) pc3[w+1] = 4'({1'b0, push_off[w]}) - 4'({1'b0, push_start}) + 4'd1;
    cnt_u = cnt - (IB_W + 1)'({uq[4], uq[2] | uq[3], uq[1] | uq[3]});
    for (int i = 0; i < 3; i++) begin
      cn3[i] = cnt_u + (IB_W + 1)'(pc3[i]);
      tl3[i] = tail + IB_W'(pc3[i]);
    end
    le24 = 1'b0;
    le28 = 1'b0;
    for (int k = 0; k < 5; k++) begin
      le24 |= uq[k] & (cnt <= (IB_W + 1)'(IB_N - 8 + k));
      le28 |= uq[k] & (cnt <= (IB_W + 1)'(IB_N - 4 + k));
    end
  end
  lv_aomux #(
      .N(3),
      .W(IB_W + 1)
  ) u_cnt (
      .sel(psel),
      .d  (cn3),
      .y  (cnt_p)
  );
  lv_aomux #(
      .N(3),
      .W(IB_W)
  ) u_tail (
      .sel(psel),
      .d  (tl3),
      .y  (tail_p)
  );
  assign push_rdy  = le24 & (~mcnt[IBM_W] | (|eq));
  assign push_near = le28;

  hw_t  [7:0]      pd;  // what goes into the lanes, an entry number modulo 8
  logic [7:0]      pv;
  logic [7:0][1:0] prow;
  always_comb
    for (int l = 0; l < 8; l++) begin
      logic [ 2:0] k;
      logic [15:0] x;
      k         = 3'(l) - tail[2:0];
      prow[l]   = tail[4:3] + 2'(3'(l) < tail[2:0]);
      pd[l].off = push_start + k;
      x         = push_data[{pd[l].off, 4'b0}+:16];
      pd[l].d   = x;
      pd[l].blk = mtail;
      pv[l]     = 1'b0;
      pd[l].eob = 1'b0;
      for (int i = 0; i < 3; i++) begin
        pv[l] |= psel[i] & ({1'b0, k} < pc3[i]);
        pd[l].eob |= psel[i] & ({1'b0, k} + 4'd1 == pc3[i]);
      end
      pd[l].last = ~push_flt & ((push_sel[2] & (pd[l].off == push_off[1])) | (push_sel[1] & (pd[l].off == push_off[0])));
      pd[l].flt = push_flt & (k == 3'd0);
      pd[l].one = ~(&x[1:0]) | push_flt | pd[l].last;
      pd[l].bad = pd[l].flt | ((&x[1:0]) & pd[l].last);
    end

  // -------------------------------------------------------------------- pop
  hw_t  [3:0]       h;  // the next four halfwords
  logic [3:0]       v;
  logic [3:0][HW:0] bk;
  for (genvar b = 0; b < 4; b++) begin : g_bank
    logic [IB_N/4-1:0]       s;
    logic [IB_N/4-1:0][HW:0] x;
    for (genvar r = 0; r < IB_N / 4; r++) begin : g_r
      assign s[r] = win[4*r+b];
      assign x[r] = {val[4*r+b], q[4*r+b]};
    end
    lv_aomux #(
        .N(IB_N / 4),
        .W(HW + 1)
    ) u_x (
        .sel(s),
        .d  (x),
        .y  (bk[b])
    );
    lv_aomux #(
        .N(4),
        .W(HW + 1)
    ) u_h (
        .sel(rot),
        .d  ({bk[(3+b)%4], bk[(2+b)%4], bk[(1+b)%4], bk[b]}),
        .y  ({v[b], h[b]})
    );
  end

  // Slot 0 takes one or two halfwords, slot 1 the one or two behind them.  If the first instruction is cut off
  // there is no second one, so the position of slot 1 only matters when "one" tells the length.
  hw_t [1:0] fh, lh;  // first and last halfword of each slot
  logic       one0;
  logic [2:0] e1;  // slot 1 ends with halfword 3, 2, 1
  assign one0 = h[0].one;
  assign e1   = {~one0 & ~h[2].one, one0 ? ~h[1].one : h[2].one, one0 & h[1].one};
  always_comb begin
    fh[0] = h[0];
    lh[0] = one0 ? h[0] : h[1];
    fh[1] = one0 ? h[1] : h[2];
    lh[1] = ({HW{e1[0]}} & h[1]) | ({HW{e1[1]}} & h[2]) | ({HW{e1[2]}} & h[3]);
    o_raw[0] = {h[1].d, h[0].d};
    o_raw[1] = one0 ? {h[2].d, h[1].d} : {h[3].d, h[2].d};
    o_v[0] = v[1] | (v[0] & one0);
    o_v[1] = one0 ? ~h[0].bad & v[1] & (h[1].one | v[2]) : ~h[1].flt & v[2] & (h[2].one | v[3]);
    for (int s = 0; s < 2; s++) begin
      o_is32[s]  = &fh[s].d[1:0];
      // An instruction cut off by a (wrong) prediction has no second halfword: what
      // follows in the queue is the predicted target, whose fault is not its own.
      o_flt2[s]  = lh[s].flt & ~fh[s].flt;
      o_flt[s]   = lh[s].flt;
      o_bogus[s] = fh[s].bad & ~fh[s].flt;
    end
  end
  assign u = {5{o_rdy & o_v[0]}} & {o_v[1] & e1[2], o_v[1] & e1[1], o_v[1] ? e1[0] : ~one0, ~o_v[1] & one0, 1'b0}
           | {4'b0, ~(o_rdy & o_v[0])};

  // block records: the one of the first halfword has the address, the one of the last halfword the prediction
  function automatic brinfo_t mkbi(input bpmeta_t m, input logic tkn, input logic [2:0] o);
    brinfo_t b;
    b.taken  = tkn;
    b.target = m.target;
    b.ghr    = m.ghr;
    b.tix    = m.tix;
    for (int t = 0; t < TG_N; t++) begin
      b.th[t] = m.tm[t] & (m.te[t].slot == o);
      b.tc[t] = m.te[t].ctr;
      b.tu[t] = m.te[t].u;
    end
    b.ras_ptr = m.ras_ptr;
    b.ras_top = m.ras_top;
    b.ctr     = m.ctr[o[2:1]];
    b.btb_way = m.btb_hit[1] & (m.btb_off[1] == o);
    b.btb_hit = b.btb_way | (m.btb_hit[0] & (m.btb_off[0] == o));
    b.ty      = BT_COND;
    return b;
  endfunction
  for (genvar s = 0; s < 2; s++) begin : g_rec
    logic    [IBM_N-1:0][            VAW-5:0] pa;
    logic    [IBM_N-1:0][$bits(bpmeta_t)+4:0] ma;
    logic    [  VAW-5:0]                      py;
    bpmeta_t                                  my;
    for (genvar i = 0; i < IBM_N; i++) begin : g_i
      assign pa[i] = mpc[i];
      assign ma[i] = {meta[i], mcause[i]};
    end
    lv_aomux #(
        .N(IBM_N),
        .W(VAW - 4)
    ) u_pc (
        .sel(fh[s].blk),
        .d  (pa),
        .y  (py)
    );
    lv_aomux #(
        .N(IBM_N),
        .W($bits(bpmeta_t) + 5)
    ) u_m (
        .sel(lh[s].blk),
        .d  (ma),
        .y  ({my, o_cause[s]})
    );
    assign o_pc[s] = {py, fh[s].off, 1'b0};
    assign o_bi[s] = mkbi(my, lh[s].last, lh[s].off);
  end

  // the view moves on by u entries
  logic [4:0][IB_N-1:0] wn;
  logic [4:0][     3:0] rn;
  logic [IB_N-1:0] win_n, clr;
  logic [3:0] rot_n, gt, cb;
  always_comb begin
    for (int k = 0; k < 5; k++) begin
      for (int i = 0; i < IB_N; i++) wn[k][i] = win[(i+IB_N-k)%IB_N];
      for (int i = 0; i < 4; i++) rn[k][i] = rot[(i+8-k)%4];
    end
    gt = {u[4], u[4] | u[3], u[4] | u[3] | u[2], ~u[0]};  // halfword 3 .. 0 is popped
    for (int b = 0; b < 4; b++) begin
      cb[b] = 1'b0;
      for (int j = 0; j < 4; j++) cb[b] |= rot[(b+4-j)%4] & gt[j];
    end
    for (int i = 0; i < IB_N; i++) clr[i] = win[i] & cb[i%4];
  end
  lv_aomux #(
      .N(5),
      .W(IB_N)
  ) u_win (
      .sel(u),
      .d  (wn),
      .y  (win_n)
  );
  lv_aomux #(
      .N(5),
      .W(4)
  ) u_rot (
      .sel(u),
      .d  (rn),
      .y  (rot_n)
  );

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      win <= IB_N'(15);
      rot <= 4'b0001;
      val <= '0;
      tail <= '0;
      mtail <= IBM_N'(1);
      cnt <= '0;
      uq <= 5'b00001;
      mcnt <= '0;
      eq <= '0;
    end else if (flush) begin
      win <= IB_N'(15);
      rot <= 4'b0001;
      val <= '0;
      tail <= '0;
      mtail <= IBM_N'(1);
      cnt <= '0;
      uq <= 5'b00001;
      mcnt <= '0;
      eq <= '0;
    end else begin
      win <= win_n;
      rot <= rot_n;
      uq  <= u;
      cnt <= push_v ? cnt_p : cnt_u;
      for (int j = 0; j < 4; j++) eq[j] <= gt[j] & h[j].eob;
      mcnt <= mcnt + (IBM_W+1)'(push_v) - (IBM_W+1)'(eq[0]) - (IBM_W+1)'(eq[1]) - (IBM_W+1)'(eq[2]) - (IBM_W+1)'(eq[3]);
      val <= val & ~clr;
      if (push_v) begin
        tail  <= tail_p;
        mtail <= {mtail[IBM_N-2:0], mtail[IBM_N-1]};
        for (int l = 0; l < 8; l++) if (pv[l]) val[{prow[l], 3'(l)}] <= 1'b1;
      end
    end
  end
  always_ff @(posedge clk) begin
    for (int i = 0; i < IB_N; i++)
    if (clr[i]) begin
      q[i].last <= 1'b0;
      q[i].flt  <= 1'b0;
      q[i].bad  <= 1'b0;
      q[i].eob  <= 1'b0;
    end
    if (push_v) begin
      for (int l = 0; l < 8; l++) q[{prow[l], 3'(l)}] <= pd[l];
      for (int i = 0; i < IBM_N; i++)
      if (mtail[i]) begin
        meta[i] <= push_meta;
        mcause[i] <= push_cause;
        mpc[i] <= push_pc[VAW-1:4];
      end
    end
  end
endmodule
