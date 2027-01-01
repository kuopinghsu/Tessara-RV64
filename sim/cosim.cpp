// ============================================================================
// Lockstep comparison against Spike (libriscv).
//
// Spike runs on its own copy of memory and executes one instruction for every
// instruction the core commits.  Sources of legal divergence are replayed from
// the core: values of uncached loads, time/cycle/instret/mip reads, the moment
// an interrupt is taken, and SC failures.
// Beside the results of the instructions it compares mtval and stval after every
// trap, address, size, value and order of every uncached access, and at the end
// the memory.
// ============================================================================
#define private public
#define protected public
#include "riscv/processor.h"
#include "riscv/mmu.h"
#include "spike_tessara_rv64.h"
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
  struct IO { uint64_t a; size_t n; uint64_t v; };
  std::deque<IO> io, ios;                            // uncached loads made by the core, uncached stores made by Spike
  uint64_t n = 0, nint = 0, ntrap = 0, npatch = 0, nstore = 0, niol = 0, nios = 0, nscf = 0;
  unsigned nhpm = TESSARA_RV64_HPM;
  bool io_bad = false;
  uint32_t dinst = 0; uint64_t dtmp = 0, ndbg = 0;   // debug mode: instruction to fetch, x8 of the debugged program
  struct H { uint64_t pc; uint32_t inst; uint64_t wd; int rd; } hist[32] = {};

  std::vector<bool> pg;                              // pages of the memory that Spike has used
  Dma dma;

  Ref(uint64_t b, uint64_t s) : base(b), size(s), pg(s >> 12) {
    m = (uint8_t*)calloc(1, s);
    cfg.isa = TESSARA_RV64_ISA;
    cfg.priv = "MSU"; cfg.pmpregions = 16; cfg.pmpgranularity = 4096; cfg.trigger_count = 0; cfg.hartids = {0};
    p = new processor_t(cfg.isa, cfg.priv, &cfg, this, 0, false, stderr, std::cerr);
    harts[0] = p;
    p->set_max_vaddr_bits(39);
    p->reset();
    tessara_rv64_choices(p);
  }
  // ---- simif_t
  char* addr_to_mem(reg_t a) override {
    if (a < base || a >= base + size) return nullptr;
    pg[(a - base) >> 12] = true; return (char*)m + (a - base);
  }
  bool mmio_fetch(reg_t a, size_t n, uint8_t* b) override {       // only the debug program is outside of the memory
    if (!p->get_state()->debug_mode) return false;
    memcpy(b, (uint8_t*)&dinst + (a & 3), n); return true;
  }
  bool mmio_load(reg_t a, size_t len, uint8_t* b) override {
    if (a >= (1ull << 40) || a >= base) return false;
    if (io.empty() || io.front().a != a || io.front().n != len) {
      printf("COSIM: uncached load of %zu bytes at %#" PRIx64 " was not made by the core (%s %zu bytes at %#" PRIx64 ")\n", len, (uint64_t)a,
             io.empty() ? "none pending" : "next is", io.empty() ? 0 : io.front().n, io.empty() ? 0 : io.front().a);
      io_bad = true; memset(b, 0, len); return true;
    }
    memcpy(b, &io.front().v, len); io.pop_front(); niol++; return true;
  }
  bool mmio_store(reg_t a, size_t len, const uint8_t* b) override {
    if (a >= base) return false;
    if (!b) return true;
    IO x{a, len, 0}; memcpy(&x.v, b, len); ios.push_back(x);
    if (Dma::here(a)) {                              // now: stores that follow in the program may be executed here before the core has sent this one
      dma.write(a, x.v);
      if (dma.go && dma.ok(base, size)) { memcpy(m + (dma.dst - base), m + (dma.src - base), dma.len); for (uint64_t k = 0; k < dma.len; k += 64) pg[(dma.dst - base + k) >> 12] = true; }
      dma.go = false;
    }
    return true;
  }
  // Spike reports an access fault for cache-block operations outside of the memory.  Devices allow loads and stores, so
  // the operation is allowed as well; in the core it has no effect there.
  bool cbo = false;
  bool reservable(reg_t a) override { return addr_to_mem(a) || (cbo && a < base); }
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
  void hpm(unsigned counters) override {
    nhpm = counters;
    tessara_rv64_counters(p, counters);
  }
  void pmp(unsigned entries) override {
    p->set_pmp_num(entries);
    for (auto& e : p->get_state()->pmpaddr) { e->val = 0; e->cfg = 0; }   // Spike opens all memory at reset, the core none
    p->get_mmu()->flush_tlb();
  }
  bool mmio(uint64_t pa, int sz, uint64_t v) override {
    if (!ios.empty()) { dump("uncached load before an older uncached store"); return false; }
    io.push_back({pa, size_t(1) << sz, v}); return true;
  }
  bool mmio_wr(uint64_t pa, int sz, uint64_t v) override {
    size_t len = size_t(1) << sz; uint64_t msk = len == 8 ? ~0ull : (1ull << (8 * len)) - 1;
    IO x = ios.empty() ? IO{0, 0, 0} : ios.front();
    if (ios.empty() || x.a != pa || x.n != len || ((x.v ^ v) & msk)) {
      char b[200]; snprintf(b, sizeof b, "uncached store: core %zu bytes at %#" PRIx64 " = %#" PRIx64 ", reference %zu bytes at %#" PRIx64 " = %#" PRIx64,
                            len, pa, v & msk, x.n, x.a, x.v);
      dump(b); return false;
    }
    ios.pop_front(); nios++; return true;
  }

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
    if (c.dbg) { if (!commit_dbg(c)) return false; }
    else if (s->pc != c.pc) {
      char b[160]; snprintf(b, sizeof b, "pc: core %016" PRIx64 ", reference %016" PRIx64 " (prv %d mcause %" PRIx64 " scause %" PRIx64 ")", c.pc, (uint64_t)s->pc,
        (int)s->prv, (uint64_t)s->mcause->read(), (uint64_t)s->scause->read());
      dump(b); return false;
    }
    unsigned op = c.inst & 0x7f, f3 = (c.inst >> 12) & 7, csr = c.inst >> 20;
    bool iscsr = op == 0x73 && f3;
    bool issc = op == 0x2f && (c.inst >> 27) == 3;
    if (issc && c.rdv && c.wd != 0) {                                         // with rd = x0 the core does not tell; assume success
      nscf += p->get_mmu()->load_reservation_address != (reg_t)-1;
      p->get_mmu()->yield_load_reservation();
    }
    bool cbz = op == 0x0f && f3 == 2 && csr == 4;
    nstore += cbz || op == 0x23 || op == 0x27 || (op == 0x2f && (c.inst >> 27) != 2 && !(issc && c.rdv && c.wd != 0));
    cbo = op == 0x0f && f3 == 2;
    uint64_t r1 = s->XPR[(c.inst >> 15) & 31];
    if (!c.dbg) step_quiet(iscsr && (csr == 0x304 || csr == 0x104));
    cbo = false;
    if (io_bad) { dump("uncached load"); return false; }
    if (!io.empty()) { dump("the core made an uncached load that is not in the program"); return false; }
    if (c.rdv) {
      uint64_t rv = c.fp ? (uint64_t)s->FPR[c.rd].v[0] : (uint64_t)s->XPR[c.rd];
      if (rv != c.wd) {
        // cycle, time, instret and the event counters that there are.  The others read as zero in both
        bool ctr = iscsr && ((((csr & 0xfe0) == 0xc00 || (csr & 0xfe0) == 0xb00) && (csr & 31) < 3 + nhpm) || csr == 0x344 || csr == 0x144
                             || csr == 0xda0 || csr == 0x7a4);       // scountovf, tinfo
        // the counters of Spike do not run, so they do not overflow: OF in mhpmevent
        if (iscsr && csr >= 0x323 && csr < 0x323 + nhpm && (rv ^ c.wd) == MHPMEVENT_OF && (c.wd & MHPMEVENT_OF)) {
          ctr = true; bool stays = (f3 & 3) == 2 || (f3 & 3) == 3 && ((f3 & 4) || !(r1 & MHPMEVENT_OF));
          if (stays) { auto& e = s->mevent[csr - 0x323]; e->write(e->read() | MHPMEVENT_OF); }
        }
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
    s->pc = tessara_rv64_pc(s->pc);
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
  // ---- debug mode: the instructions of the debug module run on Spike, too
  bool debug(uint64_t dpc) override {
    auto* s = p->get_state();
    s->pc = tessara_rv64_pc(s->pc);
    if (s->pc != dpc) {
      char b[128]; snprintf(b, sizeof b, "debug mode entered at: core %016" PRIx64 ", reference %016" PRIx64, dpc, (uint64_t)s->pc); dump(b); return false;
    }
    p->clear_waiting_for_interrupt(); p->enter_debug_mode(0, 0); ndbg++;
    return true;
  }
  bool resume() override {
    auto* s = p->get_state();
    s->debug_mode = false; s->pc = s->dpc->read() & ~reg_t(1);
    p->set_privilege(s->dcsr->prv, false);
    if (s->prv != PRV_M) s->mstatus->write(s->mstatus->read() & ~reg_t(MSTATUS_MPRV));
    return true;
  }
  bool commit_dbg(const Commit& c) {
    auto* s = p->get_state();
    unsigned csr = c.inst >> 20, rs1 = (c.inst >> 15) & 31;
    if ((c.inst & 0x7f) == 0x73 && (csr == 0x7b4 || csr == 0x7b5)) {         // DDATA, DTMP: csrw csr, rs1 or csrr rd, csr
      if (csr == 0x7b5 && rs1) dtmp = s->XPR[rs1];
      if (csr == 0x7b5 && c.rdv && c.wd != dtmp) { dump("x8 is not restored"); return false; }
      if (c.rdv) s->XPR.write(c.rd, c.wd);
      return true;
    }
    if (c.inst == 0x30200073 || c.inst == 0x10200073) return true;           // mret, sret: only end the program
    dinst = c.inst; s->pc = c.pc; p->get_mmu()->flush_icache();
    if (c.rvc) { dump("compressed instruction in the program buffer: not supported by the checker"); return false; }
    step_quiet(false);
    if (io_bad) { dump("uncached load"); return false; }
    if (!s->debug_mode || s->pc != c.pc + 4) { dump("instruction of the debug module"); return false; }
    if (c.rdv && csr == 0x7b0 && (c.inst & 0x7f) == 0x73) {                  // the cause is checked by the test program
      if ((s->XPR[c.rd] ^ c.wd) & 0xb007) { dump("dcsr"); return false; }
      s->XPR.write(c.rd, c.wd);
    }
    return true;
  }
  bool xtval(uint64_t mt, uint64_t st) override {
    auto* s = p->get_state(); uint64_t rm = s->mtval->read(), rs = s->stval->read();
    if (rm == mt && rs == st) return true;
    char b[200]; snprintf(b, sizeof b, "after a trap: core mtval %016" PRIx64 " stval %016" PRIx64 ", reference mtval %016" PRIx64 " stval %016" PRIx64, mt, st, rm, rs);
    dump(b); return false;
  }
  bool memory(const uint8_t* cm, const std::vector<bool>& cpg, uint64_t nst) override {
    uint64_t nd = 0, first = 0, left = nstore > nst + nios ? nstore - nst - nios : 0;   // stores that are still in the core
    for (uint64_t k = 0; k < size; k += 4096)
      if ((pg[k >> 12] || cpg[k >> 12]) && memcmp(cm + k, m + k, 4096))
        for (uint64_t j = k; j < k + 4096; j += 8) if (memcmp(cm + j, m + j, 8) && !nd++) first = base + j;
    if (nd <= left) return true;
    printf("COSIM MISMATCH at the end: %" PRIu64 " dwords of the memory differ, the first at %#" PRIx64 ", with %" PRIu64 " stores under way\n", nd, first, left);
    return false;
  }
  void report() override {
    printf("cosim: %" PRIu64 " instructions matched, %" PRIu64 " traps (%" PRIu64 " interrupts), %" PRIu64 " counter/mip reads replayed\n", n, ntrap, nint, npatch);
    if (niol || nios) printf("cosim: %" PRIu64 " uncached loads and %" PRIu64 " uncached stores matched\n", niol, nios);
    if (nscf) printf("cosim: %" PRIu64 " times SC failed with a reservation\n", nscf);
    if (ndbg) printf("cosim: debug mode entered %" PRIu64 " times\n", ndbg);
  }
};
}
Cosim* make_cosim(uint64_t base, uint64_t size) { return new Ref(base, size); }

std::string disassemble_rv64(uint32_t inst) {
  static const isa_parser_t isa(TESSARA_RV64_ISA, "MSU");
  static const disassembler_t disassembler(&isa);
  return disassembler.disassemble(insn_t(inst));
}
