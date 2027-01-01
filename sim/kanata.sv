// Follow the real fetch, queue and execution handshakes without adding RTL state.
module kanata import lv_pkg::*; (input logic clk, rst_n);
  `define CORE lv_core
  `define FE lv_core.u_fe
  `define IB lv_core.u_fe.u_ib
  `define LSU lv_core.u_lsu
  `define DC lv_core.u_lsu.u_dc

  typedef longint unsigned tick_t;
  typedef longint unsigned id_t;
  typedef struct packed { tick_t origin, f0, f1, f2, ib; } fetch_t;
  // Keep these in the same order as kanata_stages in tb.cpp.
  typedef enum int unsigned {
    F0, F1, F2, IB, D, RN, DS, IS, EX, M1, M2, M3, M4, C,
    RR_I0, RR_I1, RR_I2, RR_I3, RR_L0, RR_L1, RR_SA, RR_FP, RR_FP0, RR_FP1, RR_M0_LD, RR_M0_SA,
    DCMISS, STADDR, STDATA, F2_ICMISS, ITLBMISS, DTLBMISS, GAP
  } stage_t;
  typedef enum int unsigned {REGISTER_DEP = 0, FORWARDING_DEP = 1} dependency_t;
  typedef struct packed { id_t id; stage_t stage; } memory_wait_t;

  import "DPI-C" function bit kanata_enabled(input int unsigned integer_ports, load_ports, input bit dedicated_store,
                                              input int unsigned fp_ports);
  import "DPI-C" function tick_t kanata_now();
  import "DPI-C" function void kanata_discard();
  import "DPI-C" function void kanata_drain(input tick_t before_cycle);
  import "DPI-C" function void kanata_fetch_stage(input tick_t origin, at_cycle, input int unsigned stage);
  import "DPI-C" function id_t kanata_begin(input tick_t origin, t0, t1, t2, tb,
                                           input longint unsigned pc, input int unsigned inst,
                                           input bit fault, incomplete);
  import "DPI-C" function void kanata_stage(input id_t id, input tick_t at_cycle, input int unsigned stage);
  import "DPI-C" function void kanata_end(input id_t id, input tick_t at_cycle, input bit flush);
  import "DPI-C" function void kanata_dependency(input id_t consumer, producer, input tick_t at_cycle,
                                                 input int unsigned dependency_type);

  bit enabled, f1_valid, f2_valid, f2_ic_wait, itlb_pending;
  tick_t itlb_origin;
  fetch_t f1, f2, ib_fetch[IB_N];
  logic [IB_W-1:0] ib_head;
  id_t [1:0][DW-1:0] fifo_ids;
  id_t [DW-1:0] rn_ids, ds_ids;
  id_t rob_ids[2*ROB_N];
  ptag_t rob_dst[2*ROB_N];
  id_t producer_ids[1 << TGW];  // physical register tag, including the integer/FP bank bit
  id_t sq_ids[SQ_N];
  id_t wb_byte_ids[WB_N][16];  // each coalesced byte keeps the store that last wrote it
  id_t m3_sq_id[NLP];
  id_t [7:0] m4_forward_ids[NLP];
  memory_wait_t load_waits[LQ_N], store_waits[SQ_N], atomic_wait;

  initial enabled = kanata_enabled(NIQ, NLP, NSP != 0, NFP);

  function automatic memory_wait_t trace_memory_wait(input memory_wait_t previous, current, input tick_t at_cycle);
    if (previous != current) begin
      if (previous.id != 0 && previous.id != current.id) kanata_stage(previous.id, at_cycle, GAP);
      if (current.id != 0) kanata_stage(current.id, at_cycle, current.stage);
    end
    return current;
  endfunction

  // The scoreboard is private to this sampling process. Update it in event order.
  /* verilator lint_off BLKSEQ */
  always @(posedge clk) begin
    if (enabled) begin
      if (!rst_n) begin
        kanata_discard();
        f1_valid = 0;
        f2_valid = 0;
        f2_ic_wait = 0;
        itlb_pending = 0;
        ib_head = '0;
        fifo_ids = '0;
        rn_ids = '0;
        ds_ids = '0;
        foreach (rob_ids[i]) rob_ids[i] = 0;
        foreach (producer_ids[i]) producer_ids[i] = 0;
        foreach (sq_ids[i]) sq_ids[i] = 0;
        foreach (wb_byte_ids[i, b]) wb_byte_ids[i][b] = 0;
        foreach (m3_sq_id[p]) m3_sq_id[p] = 0;
        foreach (m4_forward_ids[p]) m4_forward_ids[p] = '0;
        foreach (load_waits[i]) load_waits[i] = '0;
        foreach (store_waits[i]) store_waits[i] = '0;
        atomic_wait = '0;
      end else begin
        tick_t now_cycle, next_cycle, oldest;
        memory_wait_t atomic_waiting;
        now_cycle = kanata_now();
        next_cycle = now_cycle + 1;

        // A future FIFO entry can backdate its first records to the F0 of its
        // first halfword. Nothing older than these outstanding fetches can appear.
        oldest = now_cycle;
        if (f1_valid && f1.origin < oldest) oldest = f1.origin;
        if (f2_valid && f2.origin < oldest) oldest = f2.origin;
        if (itlb_pending && itlb_origin < oldest) oldest = itlb_origin;
        if (`IB.v[0] && ib_fetch[ib_head].origin < oldest) oldest = ib_fetch[ib_head].origin;
        kanata_drain(oldest);

        if (f2_valid) begin
          bit waiting;
          // The first F2 cycle is the lookup that detects the miss.
          waiting = now_cycle > f2.f2 && `FE.ic_wait;
          if (waiting != f2_ic_wait) kanata_fetch_stage(f2.origin, now_cycle, waiting ? F2_ICMISS : F2);
          f2_ic_wait = waiting;
        end

        // An ITLB miss replays the same fetch. Keep its original timestamps until
        // the retried fetch supplies the instruction's first halfword.
        if (`FE.rd.valid) itlb_pending = 0;
        else if (f2_valid && `FE.f2_replay) begin
          itlb_pending = 1;
          itlb_origin = f2.origin;
          kanata_fetch_stage(itlb_origin, f2.f0, F0);
          kanata_fetch_stage(itlb_origin, f2.f1, F1);
          kanata_fetch_stage(itlb_origin, f2.f2, F2);
          kanata_fetch_stage(itlb_origin, next_cycle, ITLBMISS);
        end else if (itlb_pending && `FE.twait && `FE.mmu_done)
          kanata_fetch_stage(itlb_origin, next_cycle, GAP);

        // Stop labeling a wait once its blocker clears, even if replay has yet to
        // win a port. Record these transitions before the cycle's M1 entries.
        for (int i = 0; i < LQ_N; i++) begin
          memory_wait_t waiting;
          stage_t stage;
          stage = GAP;
          if (`LSU.lq_v[i]) begin
            case (`LSU.lq_st[i])
              `LSU.LS_TLB: stage = DTLBMISS;
              `LSU.LS_MSHR:
                if (`LSU.ms_v[`LSU.lq_id[i]] && !`LSU.ms_beat[`LSU.lq_id[i]][`LSU.lq_pa[i][5:4]])
                  stage = DCMISS;
              `LSU.LS_STA:
                if (!`LSU.le[i] && !is_killed(`CORE.kill, `LSU.lq_rob[i])) stage = STADDR;
              `LSU.LS_SQ:
                if (!`LSU.le[i] && !is_killed(`CORE.kill, `LSU.lq_rob[i]) && `LSU.lq_cov[i]) begin
                  logic [SQ_W-1:0] sq;
                  sq = `LSU.lq_wsq[i][SQ_W-1:0];
                  // This load can forward after the store's physical address and data
                  // are ready. Partial overlaps and ordering barriers wait for SQ drain.
                  if (!`LSU.sq_pok[sq]) stage = STADDR;
                  else if (!`LSU.sq_unc[sq] && `LSU.sq_pa[sq] == `LSU.lq_pa[i][PAW-1:12] && !`LSU.sq_soon[sq])
                    stage = STDATA;
                end
              default: ;
            endcase
          end
          waiting = stage == GAP ? '0 : '{rob_ids[`LSU.lq_rob[i]], stage};
          load_waits[i] = trace_memory_wait(load_waits[i], waiting, now_cycle);
        end
        for (int i = 0; i < SQ_N; i++) begin
          memory_wait_t waiting;
          waiting = '0;
          // The store's translation wait begins in the SQ while its last M4
          // cycle is still visible. Start the stall after that M4 cycle.
          if (`LSU.sq_v[i] && `LSU.sq_tw[i] &&
              !(`LSU.m4[SP].v && `LSU.m4[SP].k == `LSU.K_STA && `LSU.m4[SP].sq[SQ_W-1:0] == SQ_W'(i)))
            waiting = '{rob_ids[`LSU.sq_rob[i]], DTLBMISS};
          store_waits[i] = trace_memory_wait(store_waits[i], waiting, now_cycle);
        end
        atomic_waiting = '0;
        if (`LSU.ast == `LSU.AM_WAIT && !`LSU.amfull &&
            `LSU.ms_v[`LSU.amid] && !`LSU.ms_beat[`LSU.amid][`LSU.h_pa[5:4]])
          atomic_waiting = '{rob_ids[`LSU.h.rob], DCMISS};
        atomic_wait = trace_memory_wait(atomic_wait, atomic_waiting, now_cycle);

        // Record stage occupancy before applying this edge's transfers.
        for (int i = 0; i < DW; i++)
          if (`FE.b_v[i]) kanata_stage(fifo_ids[`FE.x_rp][i], now_cycle, D);
        for (int i = 0; i < NIQ; i++)
          if (`CORE.e_v[i]) kanata_stage(rob_ids[`CORE.e_r[i]], now_cycle, EX);
        for (int n = 0; n < NFP; n++)
          if (`CORE.fx_v[n]) kanata_stage(rob_ids[`CORE.fx_r[n]], now_cycle, EX);
        for (int p = 0; p < NMP; p++) begin
          if (`LSU.m1[p].v && `LSU.m1[p].k != `LSU.K_PTW)
            kanata_stage(rob_ids[`LSU.m1[p].rob], now_cycle, M1);
          if (`LSU.m2[p].v && `LSU.m2[p].k != `LSU.K_PTW)
            kanata_stage(rob_ids[`LSU.m2[p].rob], now_cycle, M2);
          if (`LSU.m3[p].v && `LSU.m3[p].k != `LSU.K_PTW)
            kanata_stage(rob_ids[`LSU.m3[p].rob], now_cycle, M3);
          if (`LSU.m4[p].v && `LSU.m4[p].k != `LSU.K_PTW)
            kanata_stage(rob_ids[`LSU.m4[p].rob], now_cycle, M4);
        end

        for (int p = 0; p < NLP; p++) begin
          logic load_done, atomic_read_done;
          load_done = `LSU.cp_ld_v[p] && `LSU.m4[p].k == `LSU.K_LD;
          atomic_read_done = `LSU.m4_alive[p] && `LSU.m4_ok[p] && !`LSU.m4_xc[p] &&
                             `LSU.m4[p].k == `LSU.K_AMO;
          if (load_done || atomic_read_done) begin
            for (int b = 0; b < 8; b++) begin
              id_t store_id;
              bit first;
              store_id = m4_forward_ids[p][b];
              first = store_id != 0;
              for (int k = 0; k < b; k++) first &= m4_forward_ids[p][k] != store_id;
              if (first) kanata_dependency(rob_ids[`LSU.m4[p].rob], store_id, now_cycle, FORWARDING_DEP);
            end
          end

          // Capture the bytes selected in M3 and report them only if the load completes in M4.
          m4_forward_ids[p] = '0;
          if (`LSU.r3_ok[p] && (`LSU.m3[p].k == `LSU.K_LD || `LSU.m3[p].k == `LSU.K_AMO)) begin
            if (`LSU.m3_fwd[p]) m4_forward_ids[p][0] = m3_sq_id[p];
            else begin
              logic [7:0] bytes_read;
              bytes_read = `LSU.bmask(`LSU.m3[p].op[1:0], `LSU.m3[p].va[2:0]);
              for (int e = 0; e < WB_N; e++)
                for (int h = 0; h < 2; h++)
                  if (`DC.wmh[p][e][h])
                    for (int b = 0; b < 8; b++)
                      if (bytes_read[b] && `DC.wmsk[e][8*h+b])
                        m4_forward_ids[p][b] = wb_byte_ids[e][8*h+b];
            end
          end
          m3_sq_id[p] = `LSU.sf_v[p] ? sq_ids[`LSU.sf_ix[p]] : 0;
        end

        // The D-cache applies accepted write-buffer enqueues after this cycle's load lookup.
        if (`DC.enq_v && `DC.enq_rdy)
          for (int b = 0; b < 8; b++)
            if (`DC.enq_mask[b])
              wb_byte_ids[`DC.eix][{`DC.enq_pa[3], 3'(b)}] = sq_ids[`LSU.sh];

        // Cancelling a speculative load consumer re-arms its issue-queue entry.
        for (int i = 0; i < NIQ; i++) begin
          if (`CORE.r_v[i] && ldv_hit(`CORE.r_l[i], `CORE.cnq[`CORE.CN_X]))
            kanata_stage(rob_ids[`CORE.r_r[i]], next_cycle, IS);
          if (`CORE.e_v[i] && ldv_hit(`CORE.e_l[i], `CORE.cnq[`CORE.CN_X]))
            kanata_stage(rob_ids[`CORE.e_r[i]], next_cycle, IS);
        end
        for (int n = 0; n < NFP; n++) begin
          if (`CORE.rf_v[n] && ldv_hit(`CORE.rf_l[n], `CORE.cnq[`CORE.CN_FX+n]))
            kanata_stage(rob_ids[`CORE.rf_r[n]], next_cycle, IS);
          if (`CORE.fx_v[n] && ldv_hit(`CORE.fx_l[n], `CORE.cnq[`CORE.CN_FX+n]))
            kanata_stage(rob_ids[`CORE.fx_r[n]], next_cycle, IS);
        end
        for (int p = 0; p < NMP; p++) begin
          if (`CORE.rm_v[p] && ldv_hit(`CORE.rm_l[p], `CORE.cnq[`CORE.CN_X]))
            kanata_stage(rob_ids[`CORE.rm_r[p]], next_cycle, IS);
          if (`LSU.m1_cn[p])
            kanata_stage(rob_ids[`LSU.m1[p].rob], next_cycle, IS);
        end

        for (int p = 0; p < NMP; p++)
          if (`LSU.m4[p].v && `LSU.m4[p].k != `LSU.K_PTW)
            kanata_stage(rob_ids[`LSU.m4[p].rob], next_cycle, GAP);

        for (int i = 0; i < NIQ + NLP + 3 + NFP; i++)
          if (`CORE.u_rob.cp_v[i]) kanata_stage(rob_ids[`CORE.u_rob.cp_rob[i]], next_cycle, C);
        if (`CORE.ex_ls.v) kanata_stage(rob_ids[`CORE.ex_ls.rob], next_cycle, C);
        if (`CORE.ex_csr.v) kanata_stage(rob_ids[`CORE.ex_csr.rob], next_cycle, C);
        for (int i = 0; i < DW; i++) begin
          rob_t r;
          r = `CORE.rob_head + rob_t'(i);
          if (`CORE.c_v[i]) begin
            kanata_end(rob_ids[r], next_cycle, 0);
            rob_ids[r] = 0;
          end
        end
        if (`CORE.kill.all || `CORE.kill.valid) begin
          for (rob_t r = `CORE.rob_head; r != `CORE.u_rob.tl; r = r + 1'b1) begin
            if (`CORE.kill.all || rob_younger(r, `CORE.kill.rob)) begin
              if (producer_ids[rob_dst[r]] == rob_ids[r]) producer_ids[rob_dst[r]] = 0;
              kanata_end(rob_ids[r], next_cycle, 1);
              rob_ids[r] = 0;
            end
          end
        end

        // Move IDs through the same slots as their instructions, oldest first.
        for (int i = 0; i < DW; i++) begin
          if (`CORE.dp_go[i]) begin
            rob_t r;
            id_t src1, src2, src3;
            r = `CORE.dp_rob[i];
            rob_ids[r] = ds_ids[i];
            if (`CORE.isst[i]) sq_ids[`CORE.dp_sq[i][SQ_W-1:0]] = ds_ids[i];
            kanata_stage(ds_ids[i], next_cycle, (`CORE.done0[i] || `CORE.ds[i].d.exc) ? C : IS);
            // Read sources before publishing the destination, in program order.
            src1 = producer_ids[`CORE.t1[i]];
            src2 = producer_ids[`CORE.t2[i]];
            src3 = producer_ids[`CORE.t3[i]];
            if (src1 != 0) kanata_dependency(ds_ids[i], src1, next_cycle, REGISTER_DEP);
            if (src2 != 0 && src2 != src1) kanata_dependency(ds_ids[i], src2, next_cycle, REGISTER_DEP);
            if (src3 != 0 && src3 != src1 && src3 != src2) kanata_dependency(ds_ids[i], src3, next_cycle, REGISTER_DEP);

            rob_dst[r] = `CORE.ds[i].d.rd_v ? {`CORE.ds[i].d.rd_fp, `CORE.ds[i].pd} : '0;
            // Keep the producer after retirement. A later dispatch can still read its value.
            if (rob_dst[r] != '0) producer_ids[rob_dst[r]] = ds_ids[i];
            ds_ids[i] = 0;
          end
          if (`CORE.killing) begin
            kanata_end(ds_ids[i], next_cycle, 1);
            ds_ids[i] = 0;
          end else if (`CORE.ds_rdy && `CORE.rn_take[i]) begin
            ds_ids[i] = rn_ids[i];
            rn_ids[i] = 0;
            kanata_stage(ds_ids[i], next_cycle, DS);
          end
          if (`CORE.killing || `CORE.be_rd.valid || `CORE.rn_sq[i]) begin
            kanata_end(rn_ids[i], next_cycle, 1);
            rn_ids[i] = 0;
          end
        end

        // The issue grants enter RR at this edge, including the last edge of the simulation.
        for (int i = 0; i < NIQ; i++)
          if (`CORE.s_v[i]) kanata_stage(rob_ids[`CORE.s_r[i]], next_cycle, RR_I0 + i);
        for (int p = 0; p < NMP; p++)
          if (`CORE.sm_v[p]) begin
            stage_t stage;
            if (p != SP) stage = stage_t'(RR_L0 + p);
            else if (NSP != 0) stage = RR_SA;
            else stage = (`CORE.sm_p[p].fu == FU_LD) ? RR_M0_LD : RR_M0_SA;
            kanata_stage(rob_ids[`CORE.sm_r[p]], next_cycle, stage);
          end
        for (int n = 0; n < NFP; n++)
          if (`CORE.sf_v[n]) kanata_stage(rob_ids[`CORE.sf_r[n]], next_cycle, NFP > 1 ? RR_FP0 + n : RR_FP);

        if (`FE.rd.valid) begin
          for (int q = 0; q < 2; q++)
            for (int i = 0; i < DW; i++) kanata_end(fifo_ids[q][i], next_cycle, 1);
          fifo_ids = '0;
          ib_head = '0;
        end else begin
          if (`FE.x_pop) begin
            for (int i = 0; i < DW; i++) begin
              id_t id;
              id = fifo_ids[`FE.x_rp][i];
              if (!`CORE.killing && !`CORE.rn_fire && `CORE.d_take[i]) begin
                rn_ids[i] = id;
                kanata_stage(id, next_cycle, RN);
              end else kanata_end(id, next_cycle, 1);
              fifo_ids[`FE.x_rp][i] = 0;
            end
          end
          if (`FE.x_push) begin
            for (int i = 0; i < DW; i++) begin
              if (`FE.x_d.v[i]) begin
                fetch_t f;
                for (int j = 0; j < 2 * DW; j++) begin
                  if (`IB.fs[i][j]) begin
                    f = ib_fetch[ib_head + IB_W'(j)];
                    fifo_ids[`FE.x_wp][i] = kanata_begin(f.origin, f.f0, f.f1, f.f2, f.ib,
                        64'($signed(`FE.x_d.pc[i])),
                        `FE.x_d.is32[i] ? `FE.x_d.raw[i] : {16'b0, `FE.x_d.raw[i][15:0]},
                        `FE.x_d.flt[i], `FE.x_d.bogus[i]);
                  end
                end
              end
            end
            for (int j = 1; j <= 2 * DW; j++)
              if (`IB.u[j]) ib_head = ib_head + IB_W'(j);
          end
          if (`FE.push_v) begin
            f2.ib = next_cycle;
            for (int j = 0; j < 8 * FSB; j++)
              if (`IB.pv[j]) ib_fetch[{`IB.prow[j], PSW'(j)}] = f2;
          end
        end

        if (`FE.f1_adv) begin
          f2 = f1;
          f2.f2 = next_cycle;
          f2_valid = 1;
          f2_ic_wait = 0;
        end else if (`FE.rd.valid || `FE.f2_replay || `FE.f2_done) f2_valid = 0;

        // A held F1 may reread the SRAMs. Keep the F0 time of the original request.
        if (`FE.rd.valid || (|`FE.fix) || `FE.f1_adv || `FE.f2_replay) f1_valid = 0;
        if (`FE.f0_fire && !f1_valid) begin
          f1 = '{origin: itlb_pending ? itlb_origin : now_cycle, f0: now_cycle, f1: next_cycle, default: '0};
          f1_valid = 1;
          itlb_pending = 0;
        end
      end
    end
  end
  /* verilator lint_on BLKSEQ */

  `undef CORE
  `undef FE
  `undef IB
  `undef LSU
  `undef DC
endmodule

bind lv_core kanata u_kanata (.clk, .rst_n);
