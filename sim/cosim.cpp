// ============================================================================
// Lockstep comparison against Spike (libriscv).
//
// Spike runs on its own copy of memory and executes one instruction for every
// instruction the core commits.  Sources of legal divergence are replayed from
// the core: values of uncached loads, time/cycle/instret/mip reads, the moment
// an interrupt is taken, and SC failures.
// ============================================================================
#define private public
#define protected public
#include "riscv/processor.h"
#include "riscv/mmu.h"
#undef private
#undef protected
#include "riscv/simif.h"
#include "riscv/disasm.h"
#include "cosim.h"
#include <deque>
#include <iostream>
#include <cinttypes>

namespace {
struct Ref : Cosim, simif_t {
  uint64_t base, size;
  uint8_t* m;
  cfg_t cfg;
  processor_t* p;
  std::map<size_t, processor_t*> harts;
  std::deque<std::pair<uint64_t,uint64_t>> io;
  uint64_t n = 0, nint = 0, ntrap = 0, npatch = 0, nspur = 0;
  bool io_bad = false;
  uint64_t misa0 = 0;
  struct H { uint64_t pc; uint32_t inst; uint64_t wd; int rd; } hist[32] = {};

  Ref(uint64_t b, uint64_t s) : base(b), size(s) {
    m = (uint8_t*)calloc(1, s);
    cfg.isa = "rv64imafdc_zicsr_zifencei_zicntr_zihpm_zba_zbb_zbs_zicond_sstc_svade";
    cfg.priv = "MSU"; cfg.pmpregions = 16; cfg.pmpgranularity = 4096; cfg.trigger_count = 0; cfg.hartids = {0};
    p = new processor_t(cfg.isa, cfg.priv, &cfg, this, 0, false, stderr, std::cerr);
    harts[0] = p;
    p->set_max_vaddr_bits(39);
    p->reset();
    misa0 = p->get_state()->misa->read();
  }
  // ---- simif_t
  char* addr_to_mem(reg_t a) override { return (a >= base && a < base + size) ? (char*)m + (a - base) : nullptr; }
  bool mmio_fetch(reg_t, size_t, uint8_t*) override { return false; }
  bool mmio_load(reg_t a, size_t len, uint8_t* b) override {
    if (a >= (1ull << 40) || a >= base) return false;
    if (io.empty() || io.front().first != a) {
      printf("COSIM: uncached load of %#" PRIx64 " was not made by the core (%s %#" PRIx64 ")\n", (uint64_t)a,
             io.empty() ? "none pending" : "next is", io.empty() ? 0 : io.front().first);
      io_bad = true; memset(b, 0, len); return true;
    }
    memcpy(b, &io.front().second, len); io.pop_front(); return true;
  }
  bool mmio_store(reg_t a, size_t, const uint8_t*) override { return a < base; }
  void proc_reset(unsigned) override {}
  const cfg_t& get_cfg() const override { return cfg; }
  const std::map<size_t, processor_t*>& get_harts() const override { return harts; }
  const char* get_symbol(uint64_t) override { return nullptr; }
  // ---- Cosim
  uint8_t* mem() override { return m; }
  void start(uint64_t pc) override {
    p->get_state()->pc = pc;
    p->get_state()->stimecmp->write(~reg_t(0));      // reset value is implementation defined
  }
  void pmp(unsigned entries) override {
    p->set_pmp_num(entries);
    for (auto& e : p->get_state()->pmpaddr) { e->val = 0; e->cfg = 0; }   // Spike opens all memory at reset, the core none
    p->get_mmu()->flush_tlb();
  }
  void mmio(uint64_t pa, uint64_t v) override { io.push_back({pa, v}); }

  void dump(const char* why) {
    printf("COSIM MISMATCH after %" PRIu64 " instructions: %s\n", n, why);
    for (int i = 31; i >= 0; i--) {
      auto& h = hist[(n - 1 - i) & 31];
      if (n <= (uint64_t)i) continue;
      printf("   %016" PRIx64 "  %-36s", h.pc, p->get_disassembler()->disassemble(insn_t(h.inst)).c_str());
      if (h.rd >= 0) printf(" %c%d=%016" PRIx64, h.rd & 32 ? 'f' : 'x', h.rd & 31, h.wd);
      printf("\n");
    }
  }
  void step_quiet(bool touches_mie) {
    auto* s = p->get_state();
    p->clear_waiting_for_interrupt();
    reg_t mip = s->mip->read(), mie = s->mie->read();
    if (mip & mie) {                                 // the core decides when to interrupt
      if (touches_mie) { s->mip->val = 0; p->step(1); s->mip->val |= mip; }
      else             { s->mie->val = 0; p->step(1); s->mie->val = mie; }
    } else p->step(1);
  }
  bool commit(const Commit& c) override {
    auto* s = p->get_state();
    hist[n & 31] = {c.pc, c.inst, c.wd, c.rdv ? (c.rd | (c.fp ? 32 : 0)) : -1};
    n++;
    if (s->pc != c.pc) {
      char b[160]; snprintf(b, sizeof b, "pc: core %016" PRIx64 ", reference %016" PRIx64 " (prv %d mcause %" PRIx64 " scause %" PRIx64 ")", c.pc, (uint64_t)s->pc,
        (int)s->prv, (uint64_t)s->mcause->read(), (uint64_t)s->scause->read());
      dump(b); return false;
    }
    unsigned op = c.inst & 0x7f, f3 = (c.inst >> 12) & 7, csr = c.inst >> 20;
    bool iscsr = op == 0x73 && f3;
    bool issc = op == 0x2f && (c.inst >> 27) == 3;
    if (issc && c.wd != 0) p->get_mmu()->yield_load_reservation();
    step_quiet(iscsr && (csr == 0x304 || csr == 0x104));
    if (iscsr && csr == 0x301) s->misa->write(misa0);   // misa is read-only in the core (WARL)
    if (iscsr && csr == 0x302) s->medeleg->write(s->medeleg->read() & 0xB3FE);   // only causes the core can raise (WARL)
    if (iscsr && csr >= 0x3b0 && csr <= 0x3ef) s->pmpaddr[csr - 0x3b0]->val &= (1ull << 38) - 1;   // 40-bit physical addresses (WARL)
    if (io_bad) { dump("uncached load"); return false; }
    if (c.rdv) {
      uint64_t rv = c.fp ? (uint64_t)s->FPR[c.rd].v[0] : (uint64_t)s->XPR[c.rd];
      if (rv != c.wd) {
        bool ctr = iscsr && ((csr & 0xfe0) == 0xc00 || (csr & 0xfe0) == 0xb00 || csr == 0x344 || csr == 0x144
                             || (csr >= 0xf11 && csr <= 0xf13) || csr == 0x7a4);   // implementation identity, tinfo
        if (ctr) { s->XPR.write(c.rd, c.wd); npatch++; }
        else {
          char b[160]; snprintf(b, sizeof b, "%c%d: core %016" PRIx64 ", reference %016" PRIx64, c.fp ? 'f' : 'x', c.rd, c.wd, rv);
          dump(b); return false;
        }
      }
    }
    return true;
  }
  bool trap(bool intr, unsigned cause, uint64_t epc) override {
    auto* s = p->get_state();
    ntrap++;
    if (s->pc != epc) {
      char b[128]; snprintf(b, sizeof b, "trap pc: core %016" PRIx64 ", reference %016" PRIx64, epc, (uint64_t)s->pc); dump(b); return false;
    }
    p->clear_waiting_for_interrupt();
    if (intr) {
      nint++;
      reg_t mip = s->mip->val, mie = s->mie->read();
      if (!((mie >> cause) & 1)) { char b[96]; snprintf(b, sizeof b, "interrupt %u taken while disabled in mie", cause); dump(b); return false; }
      s->mie->val = reg_t(1) << cause; s->mip->val = reg_t(1) << cause;
      p->step(1);
      s->mie->val = mie; s->mip->val = mip;
    } else {
      step_quiet(false);
      if (io_bad) { dump("uncached load"); return false; }
    }
    bool toS = s->prv == PRV_S;
    uint64_t sc = toS ? s->scause->read() : s->mcause->read(), se = toS ? s->sepc->read() : s->mepc->read();
    uint64_t want = (intr ? 1ull << 63 : 0) | cause;
    bool moved = s->pc != epc && s->prv != PRV_U;
    if (!moved || sc != want || se != epc) {
      char b[200]; snprintf(b, sizeof b, "trap: core cause %" PRIx64 " epc %016" PRIx64 "; reference prv %d cause %" PRIx64 " epc %016" PRIx64 " pc %016" PRIx64,
                            want, epc, (int)s->prv, sc, se, (uint64_t)s->pc);
      dump(b); return false;
    }
    return true;
  }
  void report() override {
    printf("cosim: %" PRIu64 " instructions matched, %" PRIu64 " traps (%" PRIu64 " interrupts), %" PRIu64 " counter/mip reads replayed\n", n, ntrap, nint, npatch);
  }
};
}
Cosim* make_cosim(uint64_t base, uint64_t size) { return new Ref(base, size); }
