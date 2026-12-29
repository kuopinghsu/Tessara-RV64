// Decoder against Spike.  sweep 32 MODE | sweep 16 : legality of every encoding; for those with 32 bits also the register that is
// written, for compressed ones the effect of the expansion
#define private public
#define protected public
#include "riscv/processor.h"
#include "riscv/mmu.h"
#include "../spike_tessara_rv64.h"
#undef private
#undef protected
#include "riscv/simif.h"
#include "riscv/disasm.h"
#include "Vdecode_tb.h"
#include <iostream>
#include <map>
#include <random>
using namespace std;
static const uint64_t B = 0x80000000, N = 1 << 20;
struct S : simif_t { cfg_t cfg; processor_t* p; map<size_t, processor_t*> h; vector<char> m = vector<char>(N);
  S() { cfg.isa = TESSARA_RV64_ISA; cfg.priv = "MSU"; cfg.pmpregions = 16; cfg.pmpgranularity = 4096; cfg.trigger_count = 0; cfg.hartids = {0};
    p = new processor_t(cfg.isa, cfg.priv, &cfg, this, 0, false, stderr, cerr); h[0] = p; p->set_max_vaddr_bits(39); p->reset(); p->enable_log_commits(); tessara_rv64_choices(p); }
  char* addr_to_mem(reg_t a) override { return a >= B && a < B + N ? &m[a - B] : nullptr; }
  bool mmio_fetch(reg_t, size_t, uint8_t*) override { return false; } bool mmio_load(reg_t, size_t, uint8_t*) override { return false; } bool mmio_store(reg_t, size_t, const uint8_t*) override { return false; }
  void proc_reset(unsigned) override {} const cfg_t& get_cfg() const override { return cfg; } const map<size_t, processor_t*>& get_harts() const override { return h; } const char* get_symbol(uint64_t) override { return nullptr; } };
enum { OK = -1, WFI = -2 };
struct M { int prv; bool fs; int frm; bool tvm, tw, tsr; const char* n; int me, se; };        // me, se: menvcfg, senvcfg; 0x80 zero, 0x40 clean and flush, 0x30 invalidate, 0x10 as flush
static const M md[] = { {3,1,0,0,0,0,"M",0,0}, {0,0,0,0,0,0,"U, FS off",0xf0,0x10}, {1,1,5,1,1,1,"S, frm 5, TVM TW TSR",0xc0,0}, {1,1,7,0,0,0,"S, frm 7",0x30,0}, {0,1,4,0,0,0,"U, frm 4",0xf0,0xf0}, {3,0,0,1,1,1,"M, FS off, TVM TW TSR",0x10,0x10} };
static void mode(S& s, const M& m) { auto* t = s.p->get_state(); s.p->set_privilege(3, false); t->menvcfg->write(m.me); t->senvcfg->write(m.se); t->mstatus->write((m.fs ? MSTATUS_FS : 0)); if (m.fs) t->frm->write(m.frm);
  t->mstatus->write((m.fs ? MSTATUS_FS : 0) | (m.tvm ? MSTATUS_TVM : 0) | (m.tw ? MSTATUS_TW : 0) | (m.tsr ? MSTATUS_TSR : 0)); s.p->set_privilege(m.prv, false); }
static int run(S& s, insn_t i, uint64_t pc, uint64_t& npc) { auto* t = s.p->get_state(); t->log_reg_write.clear(); t->log_mem_read.clear(); t->log_mem_write.clear();
  try { npc = s.p->decode_insn(i)(s.p, i, pc); return OK; } catch (trap_t& t) { return t.cause(); } catch (...) { return WFI; } }
// the register that the instruction has written: 1 to 31, or 32 + number for the floating-point ones; 0: none, or x0
static int dest(S& s) { for (auto& l : s.p->get_state()->log_reg_write) if ((l.first & 15) < 2 && l.first) return (l.first & 15) * 32 + (int)(l.first >> 4); return 0; }
int main(int c, char** a) {
  S s; Vdecode_tb d; auto* t = s.p->get_state(); uint64_t n = 0, bad = 0, ni = 0; auto* dis = s.p->get_disassembler();
  auto dut = [&](uint32_t w, const M& m) { d.raw = w; d.prv = m.prv; d.fs_off = !m.fs; d.frm = m.frm; d.tvm = m.tvm; d.tw = m.tw; d.tsr = m.tsr;
    int ci = m.me >> 4 & 3, si = m.se >> 4 & 3; bool cf = m.prv == 3 || (m.me & 0x40 && (m.prv == 1 || m.se & 0x40)), iv = m.prv == 3 || (ci && (m.prv == 1 || si)), fl = m.prv != 3 && (ci == 1 || (m.prv == 0 && si == 1)), ze = m.prv == 3 || (m.me & 0x80 && (m.prv == 1 || m.se & 0x80));
    d.cbe = cf << 3 | iv << 2 | fl << 1 | ze; d.eval(); };
  auto say = [&](uint32_t w, const M& m, const char* what, int r) { if (++bad <= 40) printf("%08x %-34s mode %s: %s (core exc %d cause %d, Spike %d)\n", w, dis->disassemble(insn_t(w)).c_str(), m.n, what, d.exc, d.cause, r); };
  if (atoi(a[1]) == 32) {
    const M& m = md[atoi(a[2])]; mode(s, m); auto ms = t->mstatus->read();
    static const int rs[] = {0, 1, 10}, rd[] = {0, 1, 9};
    for (int o = 0; o < 32; o++) for (int f = 0; f < 8; f++) { if (o == 0x1c && f != 0 && f != 4) continue;       // CSR instructions: checked on the whole core
      for (int k = 0; k < 4096; k++) for (int r : rs) for (int q : rd) {
        uint32_t w = (k << 20) | (r << 15) | (f << 12) | (q << 7) | (o << 2) | 3; dut(w, m);
        if ((o & 7) == 7) { if (!d.exc || d.cause != 2) say(w, m, "longer than 32 bits, not illegal", 0); n++; continue; }
        for (int x = 1; x < 32; x++) t->XPR.write(x, B + 0x8000);
        uint64_t np; int e = run(s, insn_t(w), B, np); n++; ni += e == 2;
        bool sys = o == 0x1c; if (sys) { if (t->prv != m.prv || t->mstatus->read() != ms) mode(s, m); }
        bool ci = d.exc && d.cause == 2; if (ci != (e == 2)) say(w, m, "legality differs", e);
        else if (!d.exc && d.cbo != ((w & 0x707f) != 0x200f ? 0 : k == 1 ? 1 : k == 4 ? 4 : k == 2 || (d.cbe & 2) ? 3 : 2)) say(w, m, "wrong cache-block operation", e);
        else if (sys && (e == 8 || e == 9 || e == 11 || e == 3) && (!d.exc || d.cause != e)) say(w, m, "cause differs", e);
        else if (d.exc && !ci && e != d.cause) say(w, m, "exception of the core only", e);
        else if (e == OK && !d.exc && dest(s) != (d.rd_v ? d.rd_fp * 32 + d.rd : 0)) say(w, m, "writes another register", dest(s)); } }
  } else {
    mt19937_64 R(1); for (const M& m : { md[0], md[1] }) { mode(s, m);
      for (uint32_t w = 0; w < 65536; w++) { if ((w & 3) == 3) continue;
        for (int k = 0; k < 24; k++) { dut(w, m);
          uint64_t x0[32]; freg_t f0[32]; vector<char> mem0;
          for (int x = 1; x < 32; x++) x0[x] = k % 3 == 0 ? B + 0x8000 + (R() % 4096) * 8 : k % 3 == 1 ? R() : (uint64_t)(int64_t)(int32_t)R() >> (R() % 40);
          x0[2] = B + 0x40000 + 16 * (R() % 64); if (k % 4 == 1) for (int x = 8; x < 16; x++) if (R() & 1) x0[x] = 0;
          for (int x = 0; x < 32; x++) { f0[x].v[0] = R(); f0[x].v[1] = ~0ull; }
          auto set = [&] { for (int x = 1; x < 32; x++) t->XPR.write(x, x0[x]); for (int x = 0; x < 32; x++) t->FPR.write(x, f0[x]); };
          for (int j = 0; j < 8; j++) { ((uint64_t*)&s.m[0x8000])[R() % 8192] = R(); ((uint64_t*)&s.m[0x40000])[R() % 256] = R(); }
          struct St { uint64_t x[32]; uint64_t f[32]; uint64_t np; int e; vector<char> lo, sp; } q[2];
          for (int v = 0; v < 2; v++) { if (v && q[0].e == 2) break;
            vector<char> keep; if (k < 6) keep = s.m; else keep.clear();
            static vector<char> cp(N); if (k < 6) cp = s.m;
            set(); insn_t i(v ? d.x : w); q[v].np = 0; q[v].e = run(s, i, B + 0x100, q[v].np);
            for (int x = 0; x < 32; x++) { q[v].x[x] = t->XPR[x]; q[v].f[x] = t->FPR[x].v[0]; }
            if (k < 6) { q[v].lo.assign(s.m.begin(), s.m.end()); s.m = cp; } }
          n++; ni += q[0].e == 2; bool ci = d.exc && d.cause == 2;
          if (ci != (q[0].e == 2)) { say(w, m, "legality differs", q[0].e); break; }
          if (ci) { if (d.inst != w) say(w, m, "mtval value", 2); break; }
          uint64_t pc = B + 0x100; bool same = q[0].e == q[1].e; if (same && q[0].e == OK) { same = q[0].np == q[1].np || (q[1].np == pc + 4 && q[0].np == pc + 2); }
          for (int x = 0; x < 32; x++) { bool link = x == 1 && q[1].x[1] == pc + 4 && q[0].x[1] == pc + 2; if (!link && q[0].x[x] != q[1].x[x]) same = false; if (q[0].f[x] != q[1].f[x]) same = false; }
          if (q[0].lo != q[1].lo) same = false;
          if (!same) { char b[80]; snprintf(b, sizeof b, "effect differs from %s", dis->disassemble(insn_t(d.x)).c_str()); say(w, m, b, q[1].e); break; } } } }
  }
  printf("%s %s: %llu cases, %llu illegal, %llu differences\n", a[1], c > 2 ? md[atoi(a[2])].n : "", (unsigned long long)n, (unsigned long long)ni, (unsigned long long)bad); return bad != 0;
}
