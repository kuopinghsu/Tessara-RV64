// ============================================================================
// SoC testbench: AXI memory with a fixed latency or a DDR5 model, CLINT, PLIC, 16550
// UART, test finisher, ELF/binary loader, optional lockstep with Spike.
// ============================================================================
#include "Vtb_top.h"
#include "verilated.h"
#ifdef KANATA
#include "Vtb_top__Dpi.h"
#endif
#ifdef TRACE
#include "verilated_fst_c.h"
#endif
#include "cosim.h"
#include "ddr5.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cinttypes>
#include <deque>
#include <string>
#include <vector>
#include <map>
#include <chrono>
#include <fcntl.h>
#include <unistd.h>
#include <termios.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <netinet/tcp.h>

static const uint64_t BASE = 0x80000000ull;
static uint8_t* mem; static uint64_t memsz = 256ull << 20;
static uint64_t cyc = 0, mt = 0;
static volatile sig_atomic_t stop_req = 0;
static struct termios tio0; static bool tio_on = false;
static void tio_restore() { if (tio_on) tcsetattr(0, TCSANOW, &tio0); }

#ifdef KANATA
static constexpr const char* kanata_stages[] = {
    "F0", "F1", "F2", "IB", "D", "RN", "DS", "IS", "EX", "M1", "M2", "M3", "M4", "C",
    "RR:I0", "RR:I1", "RR:I2", "RR:I3", "RR:L0", "RR:L1", "RR:SA", "RR:FP", "RR:FP0", "RR:FP1", "RR:M0-LD", "RR:M0-SA",
    "DCMISS", "STADDR", "STDATA", "F2:ICMISS", "ITLBMISS", "DTLBMISS"
};
static std::map<uint64_t, unsigned> kanata_ops;
static std::map<uint64_t, std::string> kanata_records;
static std::map<uint64_t, std::vector<std::pair<uint64_t, unsigned>>> kanata_fetch_stages;
static FILE* kanata_file;
static std::string kanata_port_layout;
static uint64_t kanata_id, kanata_retired, kanata_cycle;

extern "C" svBit kanata_enabled(unsigned integer_ports, unsigned load_ports, svBit dedicated_store, unsigned fp_ports) {
  if (!kanata_file) return false;
  for (unsigned i = 0; i < integer_ports; i++)
    kanata_port_layout += "I" + std::to_string(i) + ",";
  for (unsigned i = 0; i < load_ports; i++)
    kanata_port_layout += !dedicated_store && i == 0 ? "M0," : "L" + std::to_string(i) + ",";
  if (dedicated_store) kanata_port_layout += "SA,";
  kanata_port_layout += fp_ports > 1 ? "FP0,FP1" : "FP";
  return true;
}
extern "C" unsigned long long kanata_now() { return cyc; }

extern "C" void kanata_fetch_stage(unsigned long long origin, unsigned long long at_cycle, unsigned stage) {
  kanata_fetch_stages[origin].emplace_back(at_cycle, stage);
}

extern "C" void kanata_drain(unsigned long long before_cycle) {
  // The frontend watermark covers fetches whose instructions have yet to leave the buffer.
  kanata_fetch_stages.erase(kanata_fetch_stages.begin(), kanata_fetch_stages.lower_bound(before_cycle));
  for (auto it = kanata_records.begin(); it != kanata_records.end() && it->first < before_cycle;) {
    if (it->first != kanata_cycle) {
      fprintf(kanata_file, "C\t%" PRIu64 "\n", it->first - kanata_cycle);
      kanata_cycle = it->first;
    }
    const auto& records = it->second;
    fwrite(records.data(), 1, records.size(), kanata_file);
    it = kanata_records.erase(it);
  }
}

extern "C" void kanata_stage(unsigned long long id, unsigned long long at_cycle, unsigned stage) {
  auto it = kanata_ops.find(id);
  if (it == kanata_ops.end() || it->second == stage) return;
  char record[64];
  auto& out = kanata_records[at_cycle];
  if (it->second < std::size(kanata_stages)) {
    snprintf(record, sizeof record, "E\t%llu\t0\t%s\n", id - 1, kanata_stages[it->second]);
    out += record;
  }
  if (stage < std::size(kanata_stages)) {
    snprintf(record, sizeof record, "S\t%llu\t0\t%s\n", id - 1, kanata_stages[stage]);
    out += record;
  }
  it->second = stage;
}

extern "C" unsigned long long kanata_begin(unsigned long long origin, unsigned long long t0,
                                           unsigned long long t1, unsigned long long t2,
                                           unsigned long long tb, unsigned long long pc, unsigned inst,
                                           svBit fault, svBit incomplete) {
  unsigned long long id = ++kanata_id;  // zero denotes an empty RTL slot
  char record[128];
  snprintf(record, sizeof record, "I\t%llu\t%llu\t0\nL\t%llu\t0\t%016llx: %08x  ", id - 1, id - 1, id - 1, pc, inst);
  auto& out = kanata_records[origin];
  out += record;
  out += fault ? "<fetch fault>" : incomplete ? "<incomplete instruction>" : disassemble_rv64(inst);
  out += '\n';
  if (id == 1) out += "L\t0\t1\tIssue ports: " + kanata_port_layout + "\n";
  kanata_ops.emplace(id, std::size(kanata_stages));
  const auto history = kanata_fetch_stages.find(origin);
  const std::vector<std::pair<uint64_t, unsigned>> empty;
  const auto& stages = history == kanata_fetch_stages.end() ? empty : history->second;
  auto stage = stages.begin();
  for (; stage != stages.end() && stage->first <= t0; ++stage)
    kanata_stage(id, stage->first, stage->second);
  kanata_stage(id, t0, 0);
  kanata_stage(id, t1, 1);
  kanata_stage(id, t2, 2);
  for (; stage != stages.end(); ++stage)
    kanata_stage(id, stage->first, stage->second);
  kanata_stage(id, tb, 3);
  return id;
}

extern "C" void kanata_end(unsigned long long id, unsigned long long at_cycle, svBit flush) {
  if (!kanata_ops.count(id)) return;
  kanata_stage(id, at_cycle, std::size(kanata_stages));
  char record[64];
  snprintf(record, sizeof record, "R\t%llu\t%" PRIu64 "\t%d\n", id - 1, kanata_retired, flush != 0);
  kanata_records[at_cycle] += record;
  if (!flush) kanata_retired++;
  kanata_ops.erase(id);
}

extern "C" void kanata_dependency(unsigned long long consumer, unsigned long long producer,
                                   unsigned long long at_cycle, unsigned dependency_type) {
  if (!kanata_ops.count(consumer)) return;
  char record[64];
  snprintf(record, sizeof record, "W\t%llu\t%llu\t%u\n", consumer - 1, producer - 1, dependency_type);
  kanata_records[at_cycle] += record;
}

extern "C" void kanata_discard() {
  while (!kanata_ops.empty()) kanata_end(kanata_ops.begin()->first, cyc, 1);
  kanata_drain(~0ull);
}
#endif

// ------------------------------------------------------------------- loaders
struct Elf { uint64_t entry = 0, tohost = 0, fromhost = 0, sig0 = 0, sig1 = 0; std::map<std::string,uint64_t> sym; };
static std::vector<uint8_t> slurp(const std::string& f) {
  FILE* h = fopen(f.c_str(), "rb"); if (!h) { fprintf(stderr, "cannot open %s\n", f.c_str()); exit(2); }
  std::vector<uint8_t> v; uint8_t b[65536]; size_t n; while ((n = fread(b, 1, sizeof b, h)) > 0) v.insert(v.end(), b, b + n); fclose(h); return v;
}
static std::vector<std::pair<uint64_t,uint64_t>> images;   // initialised parts of memory
static void put(uint64_t pa, const void* d, size_t n) {
  if (pa < BASE || pa + n > BASE + memsz) { fprintf(stderr, "image at %#" PRIx64 " is outside of memory\n", pa); exit(2); }
  memcpy(mem + (pa - BASE), d, n); images.push_back({pa - BASE, n});
}
template<class T> static T rd(const std::vector<uint8_t>& v, size_t o) { T x{}; if (o + sizeof(T) <= v.size()) memcpy(&x, &v[o], sizeof x); return x; }
static Elf load_elf(const std::string& f) {
  auto v = slurp(f); Elf e;
  if (v.size() < 64 || memcmp(&v[0], "\177ELF\2", 5)) { fprintf(stderr, "%s is not an ELF64 file\n", f.c_str()); exit(2); }
  e.entry = rd<uint64_t>(v, 24);
  uint64_t ph = rd<uint64_t>(v, 32), sh = rd<uint64_t>(v, 40); unsigned pn = rd<uint16_t>(v, 56), sn = rd<uint16_t>(v, 60);
  for (unsigned i = 0; i < pn; i++) { size_t o = ph + i * 56; if (rd<uint32_t>(v, o) != 1) continue;
    uint64_t off = rd<uint64_t>(v, o + 8), pa = rd<uint64_t>(v, o + 24), fs = rd<uint64_t>(v, o + 32); if (fs && off + fs <= v.size()) put(pa, &v[off], fs); }
  for (unsigned i = 0; i < sn; i++) { size_t o = sh + i * 64; if (rd<uint32_t>(v, o + 4) != 2) continue;
    uint64_t so = rd<uint64_t>(v, o + 24), sz = rd<uint64_t>(v, o + 32), lk = rd<uint32_t>(v, o + 40), str = rd<uint64_t>(v, sh + lk * 64 + 24);
    for (uint64_t k = so; k + 24 <= so + sz; k += 24) { uint64_t nm = str + rd<uint32_t>(v, k); if (nm < v.size()) e.sym[(const char*)&v[nm]] = rd<uint64_t>(v, k + 8); } }
  auto g = [&](const char* n) { auto i = e.sym.find(n); return i == e.sym.end() ? 0 : i->second; };
  e.tohost = g("tohost"); e.fromhost = g("fromhost"); return e;
}

// ------------------------------------------------------------------- devices
struct Uart {
  uint8_t ier = 0, lcr = 0, mcr = 0, scr = 0, dll = 0, dlm = 0, fcr = 0; bool thri = false; std::deque<uint8_t> rx; FILE* log = nullptr; bool echo = true;
  std::string line; std::string expect, last; bool seen = false; uint64_t ntx = 0;
  void reset() { ier = lcr = mcr = scr = dll = dlm = fcr = 0; thri = false; rx.clear(); }       // the text so far stays
  uint8_t iir() { if ((ier & 1) && !rx.empty()) return 4; if ((ier & 2) && thri) return 2; return 1; }
  bool irq() { return !(iir() & 1); }
  uint8_t read(unsigned a) {
    switch (a & 7) {
      case 0: if (lcr & 0x80) return dll; if (rx.empty()) return 0; { uint8_t c = rx.front(); rx.pop_front(); return c; }
      case 1: return lcr & 0x80 ? dlm : ier;
      case 2: { uint8_t i = iir(); if (i == 2) thri = false; return i | (fcr & 1 ? 0xc0 : 0); }
      case 3: return lcr; case 4: return mcr; case 5: return 0x60 | (rx.empty() ? 0 : 1); case 6: return 0xb0; default: return scr; }
  }
  void write(unsigned a, uint8_t d) {
    switch (a & 7) {
      case 0: if (lcr & 0x80) { dll = d; break; } thri = true; ntx++;
        if (echo) { fputc(d, stdout); if (d == '\n' || rx.empty()) fflush(stdout); } if (log) { fputc(d, log); if (d == '\n') fflush(log); }
        last.push_back(d); if (last.size() > 4096) last.erase(0, 2048); if (!expect.empty() && !seen && last.find(expect) != std::string::npos) seen = true; break;
      case 1: if (lcr & 0x80) dlm = d; else { if (!(ier & 2) && (d & 2)) thri = true; ier = d & 15; } break;
      case 2: fcr = d; if (d & 2) rx.clear(); break; case 3: lcr = d; break; case 4: mcr = d; break; case 7: scr = d; break; }
  }
} uart;
struct Plic {
  uint32_t prio[32] = {}, en[2] = {}, thr[2] = {}, pend = 0, act = 0, lvl = 0;
  void level(int i, bool v) { if (v) { lvl |= 1u << i; } else lvl &= ~(1u << i); pend |= lvl & ~act; pend &= lvl | 0; }
  int best(int c) { int b = 0; uint32_t bp = 0; for (int i = 1; i < 32; i++) if ((pend & ~act & en[c]) >> i & 1) if (prio[i] > bp) { bp = prio[i]; b = i; } return bp > thr[c] ? b : 0; }
  uint32_t read(uint32_t a) {
    if (a < 0x1000) return a < 128 ? prio[a >> 2] : 0; if (a == 0x1000) return pend; if (a >= 0x2000 && a < 0x2100) return (a & 0x7c) ? 0 : en[(a >> 7) & 1];
    if (a >= 0x200000 && a < 0x202000) { int c = (a >> 12) & 1; if ((a & 0xfff) == 0) return thr[c]; if ((a & 0xfff) == 4) { int i = best(c); if (i) { pend &= ~(1u << i); act |= 1u << i; } return i; } }
    return 0; }
  void write(uint32_t a, uint32_t d) {
    if (a < 0x1000) { if (a < 128 && a) prio[a >> 2] = d & 7; } else if (a >= 0x2000 && a < 0x2100) { if (!(a & 0x7c)) en[(a >> 7) & 1] = d & ~1u; }
    else if (a >= 0x200000 && a < 0x202000) { int c = (a >> 12) & 1; if ((a & 0xfff) == 0) thr[c] = d & 7; else if ((a & 0xfff) == 4 && d < 32) act &= ~(1u << d); } }
} plic;
static Dma dma;
static uint64_t mtimecmp = ~0ull; static uint32_t msip = 0;
static int exit_code = -1; static std::string exit_why;
static bool dev_ok(uint64_t a) { return (a >= 0x2000000 && a < 0x2010000) || (a >= 0xc000000 && a < 0x10000000) || (a >= 0x10000000 && a < 0x10000100) || Dma::here(a) || (a >= 0x100000 && a < 0x101000); }
static uint64_t dev_read(uint64_t a, int sz) {
  if (Dma::here(a)) return dma.read(a);
  if (a >= 0x10000000) return uart.read(a);
  if (a >= 0xc000000) return plic.read(a - 0xc000000);
  if (a >= 0x2000000) { uint64_t o = a - 0x2000000, v = 0; if (o < 4) v = msip; else if ((o & ~7ull) == 0x4000) v = mtimecmp; else if ((o & ~7ull) == 0xbff8) v = mt; if (sz < 3 && (o & 4) && o >= 0x4000) v >>= 32; return v; }
  return 0;
}
static void dev_write(uint64_t a, int sz, uint64_t d) {
  if (Dma::here(a)) dma.write(a, d);
  else if (a >= 0x10000000) uart.write(a, d);
  else if (a >= 0xc000000) plic.write(a - 0xc000000, d);
  else if (a >= 0x2000000) { uint64_t o = a - 0x2000000; auto w = [&](uint64_t& r) { if (sz == 3) r = d; else if (o & 4) r = (r & 0xffffffffull) | (d << 32); else r = (r & ~0xffffffffull) | (uint32_t)d; };
    if (o < 4) msip = d & 1; else if ((o & ~7ull) == 0x4000) w(mtimecmp); else if ((o & ~7ull) == 0xbff8) w(mt); }
  else if (a == 0x100000) { uint32_t v = d; if ((v & 0xffff) == 0x5555) { exit_code = 0; exit_why = "power off"; } else if ((v & 0xffff) == 0x3333) { exit_code = v >> 16 ? v >> 16 : 1; exit_why = "test finisher: fail"; } else if ((v & 0xffff) == 0x7777) { exit_code = 0; exit_why = "reset request"; } }
}

// ------------------------------------------------------------------ AXI slave
struct RReq { uint64_t addr, due; unsigned len, size, burst, id, beat; bool io; uint64_t iov; uint64_t seq = 0; std::vector<uint8_t> old{}; };
struct WReq { uint64_t addr; unsigned len, size, id, beat; std::vector<uint8_t> d{}, m{}; };      // d, m: bytes and their mask with --mix
// source of a transfer from its ID, see axid_d in rtl/lv_pkg.sv: 1 instruction cache, 2 not cached, 0 data cache (0 to 3, 12 to 15 and with a fifth bit)
static unsigned axi_src(unsigned id) { unsigned s = id >> 2 & 3; return s == 3 ? 0 : s; }
static uint64_t rng = 88172645463325252ull; static uint64_t rnd() { rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17; return rng; }

// ------------------------------------------------------------------ JTAG
// Server for the remote bitbang protocol of OpenOCD, one character every DIV cycles.  With wait the simulation stands still
// until the next character comes, so that a run always takes the same number of cycles.
struct Jtag {
  static const int DIV = 5;                          // TCK = clk / 10; that is only possible without any delay outside of the core
  int lfd = -1, fd = -1; bool wait = false; std::string in; size_t at = 0; int tck = 0, tms = 1, tdi = 0, trst_n = 1;
  void open(int port) {
    sockaddr_in a{}; a.sin_family = AF_INET; a.sin_port = htons(port); a.sin_addr.s_addr = htonl(INADDR_LOOPBACK); socklen_t n = sizeof a; int one = 1;
    lfd = socket(AF_INET, SOCK_STREAM, 0); setsockopt(lfd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    if (lfd < 0 || bind(lfd, (sockaddr*)&a, sizeof a) || listen(lfd, 1)) { perror("jtag"); exit(2); }
    getsockname(lfd, (sockaddr*)&a, &n); printf("jtag: remote bitbang on port %d\n", ntohs(a.sin_port)); fflush(stdout);
    if (!wait) fcntl(lfd, F_SETFL, O_NONBLOCK);
  }
  void step(int tdo) {
    if (fd < 0) { if (lfd < 0) return; fd = accept(lfd, nullptr, nullptr); if (fd < 0) return; int one = 1; setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one); }
    if (at == in.size()) {
      char b[4096]; ssize_t n = recv(fd, b, sizeof b, wait ? 0 : MSG_DONTWAIT);
      if (n < 0 && !wait) return;
      if (n <= 0) { close_client(); return; }
      in.assign(b, n); at = 0;
    }
    char c = in[at++];
    if (c >= '0' && c <= '7') { tck = (c - '0') >> 2 & 1; tms = (c - '0') >> 1 & 1; tdi = (c - '0') & 1; }
    else if (c >= 'r' && c <= 'u') trst_n = !((c - 'r') >> 1);
    else if (c == 'R') { char r = tdo ? '1' : '0'; if (send(fd, &r, 1, 0) != 1) close_client(); }
    else if (c == 'Q') close_client();
  }
  void close_client() { close(fd); fd = -1; in.clear(); at = 0; if (wait) { close(lfd); lfd = -1; } }
} jtag;

static void usage() {
  printf("tb_top [options] [file.elf]\n"
    "  --bin file@addr      load a raw image (repeatable)\n  --boot addr          first pc (default: ELF entry or 0x80000000)\n  --mem MB             memory size (256)\n"
    "  --lat N              cycles from read request to first beat (60)\n  --ddr5 LIST          DDR5 memory instead of the fixed latency, such as 5600B,clk=600,ch=1; \"on\" for the defaults (see below)\n  --rand               random AXI back pressure\n  --wlat N             cycles from the last beat of a write to its answer (4)\n  --mix                writes with different ids are carried out and answered in any order, each within twice that time, and the beats of reads with different ids come mixed, as AXI allows\n  --awhold N           after the address of a write the bus takes no other one for up to N cycles\n  --errline addr       reads of this cache line are answered with an error\n  --errn N             ... only the first N of them\n  --werr               about half of the writes are answered with an error, although they are carried out: the core ignores it\n  --max N              stop after N cycles\n"
    "  --cosim              compare every instruction with Spike\n  --tdiv N             core cycles per mtime tick (100)\n  --no-ff              do not fast-forward time during WFI\n  --ff N               mtime ticks per cycle during WFI (1)\n"
    "  --uart-log file      copy of the console output\n  --stdin              connect the terminal to the UART\n  --send text          type text (\\n allowed) after --expect was printed\n  --expect text        see --send; without --send: stop there\n"
    "  --btrace file        committed branches and jumps, for sim/bpmodel.cpp (window: --log-from/--log-to)\n"
    "  --kanata file        pipeline trace for Kanata (KANATA=1 build)\n"
    "  --log file [--log-from N --log-to N]  commit log\n  --wave file.fst [--wave-from N --wave-to N]   (TRACE build)\n  --seed N  --stats  --events (all performance events)  --quiet\n"
    "  --jtag port          JTAG for OpenOCD (remote_bitbang), 0: any free port\n  --jtag-wait          ... time passes only with the traffic of the debugger, for tests\n"
    "  --gate               stop the clock in WFI while no interrupt, bus transfer or debugger needs it (not with --stdin, --send)\n"
    "\nDDR5 parameters (defaults; the environment variable LV_DDR5 is used without --ddr5):\n  %s\n", Ddr5::help());
}
// ------------------------------------------------------- performance events
// Counts of the test bench, from the commits, the bus and the traps, against the sums of the events in the core (evs of tb_top.sv).
#include "../sw/include/tessara_pmu.h"
struct Own {
  uint64_t cyc = 0, inst = 0, ld = 0, st = 0, br = 0, ret = 0, fp = 0, csr = 0, amo = 0, fence = 0, fencei = 0, sfence = 0, xret = 0, cbo = 0, trap = 0, irq = 0, pf = 0,
           wfi = 0, sta = 0, stn[6] = {}, nr = 0, ari = 0, ard = 0, aru = 0, rb = 0, awd = 0, awu = 0, wb = 0, arw = 0, ww = 0, wopen = 0, open = 0, osum = 0, obusy = 0; unsigned width = 0;
  void commit(uint32_t x) {
    unsigned op = x & 0x7f, f3 = x >> 12 & 7, f7 = x >> 25, rd = x >> 7 & 31, rs1 = x >> 15 & 31, imm = x >> 20; inst++;
    auto lk = [](unsigned r) { return r == 1 || r == 5; };
    if (op == 0x03 || op == 0x07) ld++;
    if (op == 0x23 || op == 0x27 || (op == 0x2f && f7 >> 2 != 2) || (op == 0x0f && f3 == 2 && imm == 4)) st++;
    if (op == 0x63 || op == 0x67 || op == 0x6f) br++;
    if (op == 0x67 && lk(rs1) && !(lk(rd))) ret++;
    if (op == 0x2f) amo++;
    if (op == 0x0f) { if (f3 == 0) fence++; else if (f3 == 1) fencei++; else if (f3 == 2) cbo++; }
    if (op == 0x73) { if (f3 & 3) csr++; else if (f3 == 0) { if (x == 0x30200073 || x == 0x10200073) xret++; else if (f7 == 9 || x == 0x18100073) sfence++; } }
    // a result in an FP register: loads, multiply-add, all of OP-FP but comparisons, classes, conversions and moves to integers
    if (op == 0x07 || (op >> 4 == 4 && (op & 3) == 3 && op <= 0x4f) || (op == 0x53 && f7 >> 2 != 0x14 && f7 >> 2 != 0x18 && f7 >> 2 != 0x1c)) fp++;
  }
  template<class M> void cycle(M* t) {
    cyc++; width = t->dw; wfi += t->wfi_idle; sta += t->nstart; stn[t->nstart < 5 ? t->nstart : 5]++; nr += !(t->c_v & 1);
    if (t->tr_v) { trap++; if (t->tr_int) irq++; else if (t->tr_cause == 12 || t->tr_cause == 13 || t->tr_cause == 15) pf++; }
    osum += open; obusy += open != 0;
    if (t->arvalid && t->arready) { open++; unsigned id = axi_src(t->arid); (id == 0 ? ard : id == 1 ? ari : aru)++; }
    if (t->arvalid && !t->arready) arw++;
    if (t->rvalid && t->rready) { rb++; if (t->rlast) open--; }
    if ((t->awvalid && !t->awready) || (t->wvalid && !t->wready && !t->awvalid && wopen)) ww++;      // data may come before their request
    if (t->awvalid && t->awready) { wopen++; (axi_src(t->awid) == 0 ? awd : awu)++; }
    if (t->wvalid && t->wready) { wb++; if (t->wlast) wopen--; }
  }
  // slack: the events arrive up to some cycles later than what the test bench sees, and the run ends in the middle of something
  template<class M> bool check(M* t, bool print, bool strict) {
    static const struct { unsigned n; const char* name; char unit; const char* text; } L[] = {
#define EV_ROW(n, name, unit, text) {n, #name, #unit[0], text},
      PMU_EVENTS(EV_ROW)
#undef EV_ROW
    };
    auto e = [t](unsigned n) { return (uint64_t)t->evs[n]; };
    if (print) for (auto& l : L) printf("  %3u %-12s %14" PRIu64 "  %9.3f/kinst  %s\n", l.n, l.name, e(l.n), 1000.0 * e(l.n) / (inst ? inst : 1), l.text);
    if (!strict || e(1) == 0) return true;            // no names inside of a netlist
    bool ok = true;
    auto same = [&](const char* what, uint64_t core, uint64_t mine, uint64_t slack) {
      uint64_t d = core > mine ? core - mine : mine - core;
      if (d > slack) { printf("event %s: %" PRIu64 " in the core, %" PRIu64 " expected\n", what, core, mine); ok = false; } };
    const uint64_t W = width;
    auto nm = [](unsigned n) { for (auto& l : L) if (l.n == n) return l.name; return "?"; };
    same("CYCLES", e(1), cyc, 0); same("INSTRET", e(2), inst, W); same("LOAD", e(8), ld, W); same("STORE", e(9), st, 2 * W);
    same("TRAP", e(12), trap, 1); same("IRQ", e(13), irq, 1); same("PAGE_FAULT", e(99), pf, 1);
    same("BR_RET", e(25), br, W); same("RETURN", e(31), ret, W); same("FP_RET", e(27), fp, W);
    same("STARTED", e(22), sta, 8); same("NO_RET", e(96), nr, 1);
    same("WFI_CYC", e(104), wfi, 0); same("CSR", e(103), csr, 2); same("XRET", e(108), xret, 1); same("AMO", e(100), amo, 1); same("CBO", e(110), cbo, 2);
    same("FENCE", e(102), fence, 2 * W); same("FENCE_I", e(107), fencei, 1); same("SFENCE", e(106), sfence, 1);
    same("BUS_RD_I", e(84), ari, 1); same("BUS_RD_D", e(85), ard, 1); same("UC_RD", e(86), aru, 1); same("BUS_RBEAT", e(87), rb, 2);
    same("BUS_WR", e(90), awd + awu, 1); same("DC_WB", e(77), awd, 1); same("UC_WR", e(91), awu, 1); same("BUS_WBEAT", e(92), wb, 1); same("BUS_AR_WAIT", e(89), arw, 1);
    same("BUS_RD_SUM", e(24), osum + rb / 4, rb / 4 + aru + 64); same("BUS_RD_BUSY", e(88), obusy, ari + ard + aru + 4);      // its last beat is taken one cycle later
    same("BUS_W_WAIT", e(93), ww, 1);
    for (unsigned k = 0; k < 6; k++) same(nm(48 + k), e(48 + k), stn[k], 1);
    // what has to add up
    same("SLOTS", e(16), W * (cyc - wfi), 2 * W); same("16 = 17 + 18 + 19 + 20", e(16), e(17) + e(18) + e(19) + e(20), 0);
    same("4 = 42 + 43 + 44", e(4), e(42) + e(43) + e(44), 0); same("7 = 71 + 72", e(7), e(71) + e(72), 1);
    same("1 = 48 + ... + 53", e(1), e(48) + e(49) + e(50) + e(51) + e(52) + e(53), 0); same("83 = 84 + 85 + 86", e(83), e(84) + e(85) + e(86), 0);
    same("90 = 77 + 91", e(90), e(77) + e(91), 0); same("84 = 5 + 33", e(84), e(5) + e(33), 5); same("85 = 6 + 75", e(85), e(6) + e(75), 16);
    uint64_t full = 0; for (unsigned k = 54; k < 60; k++) { full += e(k); if (e(k) > e(11) + 2) { printf("event %s: more than the cycles in which an instruction waits\n", nm(k)); ok = false; } }
    if (e(11) > full + e(20) / W + 2) { printf("event DS_STALL: %" PRIu64 " cycles, but only %" PRIu64 " with a reason\n", e(11), full + e(20) / W); ok = false; }
    if (e(41) > e(4) || e(74) > e(6) || e(76) > e(75) || e(80) > e(23) || e(88) > e(24) || e(26) > e(3) || e(28) > e(8) || e(29) > e(8) || e(30) > e(8) || e(68) > e(9) + W || e(101) > e(100) || e(17) + W < e(2)) {
      printf("events: a part is more than the whole\n"); ok = false; }
    return ok;
  }
};

int main(int argc, char** argv) {
  std::string kanata_path;
  std::string elf, uartlog, wave, clog, btr, send, ddrs = getenv("LV_DDR5") ? getenv("LV_DDR5") : ""; std::vector<std::pair<std::string,uint64_t>> bins; uint64_t boot = 0, maxc = ~0ull, tdiv = 100, lat = 60, lf = 0, lt = ~0ull, wf = 0, wt = ~0ull, statn = 0;
  uint64_t ffn = 1, errline = 0, errn = ~0ull, wlat = 4, awhold = 0, aw_at = 0; bool mix = false, werr = false; int jport = -1; bool gate = false; int off = 0; uint64_t ngate = 0;
  bool cosim = false, randbp = false, ff = true, use_stdin = false, stats = false, quiet = false, events = false; Own own; int seed = 1;
  for (int i = 1; i < argc; i++) { std::string a = argv[i]; auto nx = [&] { if (++i >= argc) { usage(); exit(2); } return std::string(argv[i]); }; auto nn = [&] { return strtoull(nx().c_str(), 0, 0); };
    if (a == "--help" || a == "-h") { usage(); return 0; }
    else if (a == "--bin") { auto s = nx(); auto k = s.rfind('@'); bins.push_back({s.substr(0, k), strtoull(s.c_str() + k + 1, 0, 0)}); }
    else if (a == "--boot") boot = nn(); else if (a == "--mem") memsz = nn() << 20; else if (a == "--lat") lat = nn(); else if (a == "--ddr5") ddrs = nx(); else if (a == "--rand") randbp = true; else if (a == "--wlat") wlat = nn(); else if (a == "--mix") mix = true; else if (a == "--awhold") awhold = nn(); else if (a == "--max") maxc = nn();
    else if (a == "--cosim") cosim = true; else if (a == "--tdiv") tdiv = nn(); else if (a == "--no-ff") ff = false; else if (a == "--ff") ffn = nn(); else if (a == "--uart-log") uartlog = nx(); else if (a == "--stdin") use_stdin = true;
    else if (a == "--send") { auto s = nx(); for (size_t k = 0; k < s.size(); k++) if (s[k] == '\\' && k + 1 < s.size() && s[k+1] == 'n') { send += '\n'; k++; } else send += s[k]; }
    else if (a == "--expect") uart.expect = nx(); else if (a == "--log") clog = nx(); else if (a == "--btrace") btr = nx(); else if (a == "--log-from") lf = nn(); else if (a == "--log-to") lt = nn();
    else if (a == "--kanata") kanata_path = nx();
    else if (a == "--wave") wave = nx(); else if (a == "--wave-from") wf = nn(); else if (a == "--wave-to") wt = nn(); else if (a == "--seed") seed = nn(); else if (a == "--stats") stats = true; else if (a == "--events") events = true; else if (a == "--stat-every") statn = nn(); else if (a == "--quiet") quiet = true;
    else if (a == "--errline") errline = nn(); else if (a == "--errn") errn = nn(); else if (a == "--werr") werr = true; else if (a == "--jtag") jport = nn(); else if (a == "--jtag-wait") jtag.wait = true; else if (a == "--gate") gate = true;
    else if (a[0] == '+') continue; else if (a[0] == '-') { usage(); return 2; } else elf = a; }
  const char* auto_wave = getenv("LV_WAVE");
  if (wave.empty() && auto_wave && strcmp(auto_wave, "1") == 0) {
    if (!elf.empty()) wave = (elf.ends_with(".elf") ? elf.substr(0, elf.size() - 4) : elf) + ".fst";
    else wave = bins.empty() ? "wave.fst" : bins.front().first + ".fst";
  }
  if (gate && (use_stdin || !send.empty())) { fprintf(stderr, "--gate does not work with --stdin and --send\n"); return 2; }
  rng += seed * 0x9E3779B97F4A7C15ull;
  mem = (uint8_t*)mmap(0, memsz, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
  Elf e; if (!elf.empty()) { e = load_elf(elf); if (!boot) boot = e.entry; }
  for (auto& b : bins) { auto v = slurp(b.first); put(b.second, v.data(), v.size()); }
  if (!boot) boot = BASE;
  Cosim* cs = nullptr; if (cosim) { cs = make_cosim(BASE, memsz); for (auto& r : images) memcpy(cs->mem() + r.first, mem + r.first, r.second); cs->start(boot); }
  if (!uartlog.empty()) uart.log = fopen(uartlog.c_str(), "w");
  uart.echo = !quiet;
  FILE* cl = clog.empty() ? nullptr : fopen(clog.c_str(), "w");
  FILE* bt = btr.empty() ? nullptr : fopen(btr.c_str(), "wb"); struct { uint64_t pc, next; uint32_t info, seq; } br{}; bool brv = false;
  signal(SIGINT, [](int) { stop_req = 1; }); signal(SIGTERM, [](int) { stop_req = 1; });
  if (use_stdin) { fcntl(0, F_SETFL, fcntl(0, F_GETFL) | O_NONBLOCK); if (isatty(0)) { tcgetattr(0, &tio0); auto t = tio0; t.c_lflag &= ~(ICANON | ECHO | ISIG); tcsetattr(0, TCSANOW, &t); tio_on = true; atexit(tio_restore); } }

  Verilated::commandArgs(argc, argv); Verilated::randReset(2); Verilated::randSeed(seed);
  auto* t = new Vtb_top;
#ifdef TRACE
  VerilatedFstC* fst = nullptr; if (!wave.empty()) { Verilated::traceEverOn(true); fst = new VerilatedFstC; t->trace(fst, 99); fst->open(wave.c_str()); }
#else
  if (!wave.empty()) { fprintf(stderr, "waves need the TRACE=1 build\n"); return 2; }
#endif
  if (!kanata_path.empty()) {
#ifdef KANATA
    kanata_file = fopen(kanata_path.c_str(), "w");
    if (!kanata_file) { perror(kanata_path.c_str()); return 2; }
    fprintf(kanata_file, "Kanata\t0004\nC=\t0\n");
#else
    fprintf(stderr, "--kanata needs the KANATA=1 RTL build\n");
    return 2;
#endif
  }
  t->clk = 0; t->rst_n = 0; t->boot_pc = boot; t->dram_end = BASE + memsz; t->mtime = 0; t->irq_msip = t->irq_mtip = t->irq_meip = t->irq_seip = 0;
  t->dbg_rst_n = 0; t->jtag_tck = 0; t->jtag_tms = 1; t->jtag_tdi = 0; t->jtag_trst_n = 1;
  t->arready = t->rvalid = t->awready = t->wready = t->bvalid = 0; t->eval();
  for (int i = 0; i < 5; i++) { t->clk = 1; t->eval(); t->clk = 0; t->eval(); }
  t->rst_n = t->dbg_rst_n = 1; t->eval();
  if (jport >= 0) { signal(SIGPIPE, SIG_IGN); jtag.open(jport); }      // a debugger that goes away does not end the simulation
  bool dbg_q = false, tr_q = false;
  if (cs) { cs->pmp(t->pmp_n); cs->hpm(t->hpm_n); }

  Ddr5* ddr = ddrs.empty() ? nullptr : Ddr5::make(ddrs); uint64_t rseq = 0;
  std::deque<RReq> rq; std::deque<WReq> wq; std::deque<unsigned> bq; std::deque<std::pair<uint64_t,unsigned>> bdue; std::deque<WReq> bdat;      // bdat: the writes of bdue
  int bcur = -1, cur = -1; uint64_t ninst = 0, lastc = 0, npf[12] = {}, wfi = 0, ncm[4] = {}, nsta[16] = {}, nst = 0, narI = 0, narD = 0; uint64_t cprv[4] = {}; bool fail = false; int sent = 0; bool done = false; uint64_t send_at = 0;
  uint64_t roi_c0 = 0, roi_i0 = 0; (void)roi_c0; (void)roi_i0;
  auto T0 = std::chrono::steady_clock::now();
  // riscv-tests convention: a non-zero value written to tohost ends the run
  uint8_t* cm = (uint8_t*)mmap(0, memsz, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);   // architectural memory (all committed stores)
  for (auto& r : images) memcpy(cm + r.first, mem + r.first, r.second);
  std::vector<bool> cpg(memsz >> 12);               // pages the core has written
  std::map<unsigned,uint64_t> un;                   // write bursts without a response, by their id
  while (!done) {
    if (jport >= 0 && cyc % Jtag::DIV == 0) { jtag.step(t->jtag_tdo); t->jtag_tck = jtag.tck; t->jtag_tms = jtag.tms; t->jtag_tdi = jtag.tdi; t->jtag_trst_n = jtag.trst_n; }
    if (t->ndmreset == t->rst_n) {                    // the debugger resets the core; the bus forgets what is under way
      if (cs) { printf("--cosim cannot follow a reset\n"); fail = true; break; }
      t->rst_n = !t->ndmreset; rq.clear(); wq.clear(); bdue.clear(); bdat.clear(); un.clear(); cur = bcur = -1; msip = 0; mtimecmp = ~0ull; plic = Plic(); uart.reset();
    }
    if (!t->rst_n || t->dbg) lastc = cyc;
    if (gate) {                                       // the clock control of a system; the clock is back after two cycles
      t->eval(); plic.level(10, uart.irq());
      if (t->wfi_idle && !t->dbg_clk_req && t->rst_n && rq.empty() && wq.empty() && bdue.empty() && !t->arvalid && !t->awvalid && !t->wvalid
          && !(msip & 1) && mt < mtimecmp && !plic.best(0) && !plic.best(1)) off = 3;
      if (off && --off) {
        ngate++; wfi++; lastc = cyc++; if (ff) mt += ffn; else if (cyc % tdiv == 0) mt++;
        if (cyc >= maxc) { exit_why = "cycle limit"; done = true; }
        if (stop_req) { exit_why = "interrupted"; done = true; }
        continue;
      }
    }
    // ------------------------------------------------ drive the AXI inputs
    bool stallr = randbp && (rnd() & 3) == 0, stalla = randbp && (rnd() & 3) == 0, stallw = randbp && (rnd() & 3) == 0;
    if (ddr) { ddr->tick(cyc); for (auto& d : ddr->done) for (auto& r : rq) if (r.seq == d.first) r.due = d.second; ddr->done.clear(); }      // a read forgotten by a reset is not found
    t->arready = rq.size() < 32 && !stalla && (!ddr || ddr->rd_room()); t->awready = wq.size() < 8 && cyc >= aw_at && !(randbp && (rnd() & 3) == 0) && (!ddr || ddr->wr_room(wq.size())); t->wready = !wq.empty() && !stallw;
    if (cur < 0 && !stallr) { for (size_t i = 0; i < rq.size(); i++) if (rq[i].due <= cyc) { bool older = false; for (size_t k = 0; k < i; k++) if (rq[k].id == rq[i].id) older = true; if (older) continue; cur = i; if (!(randbp || mix) || (rnd() & 1)) break; } }
    static bool rhold = false;
    t->rvalid = cur >= 0 && (rhold || !stallr);
    if (t->rvalid) {
      auto& r = rq[cur]; uint64_t a = r.addr; unsigned nb = 1u << r.size;
      if (r.burst == 2) { uint64_t tot = (uint64_t)nb * (r.len + 1), b = r.addr & ~(tot - 1); a = b + ((r.addr + r.beat * nb) & (tot - 1)); } else a = r.addr + r.beat * nb;
      uint32_t w[4] = {0,0,0,0};
      if (r.io) { uint8_t b[16] = {}; unsigned o = r.addr & 15; for (unsigned k = 0; k < nb; k++) b[o + k] = r.iov >> (8 * k); memcpy(w, b, 16); t->rresp = dev_ok(r.addr) ? 0 : 3; }
      else { uint64_t al = a & ~15ull; if (al >= BASE && al + 16 <= BASE + memsz) { if (r.old.empty()) memcpy(w, mem + (al - BASE), 16); else memcpy(w, &r.old[al & 63], 16); t->rresp = errline && errn && (al & ~63ull) == errline ? 2 : 0; } else t->rresp = 3; }
      for (int k = 0; k < 4; k++) t->rdata[k] = w[k];
      t->rid = r.id; t->rlast = r.beat == r.len;
    }
    if (bcur < 0) for (size_t i = 0; i < bdue.size() && (mix || !i); i++) if (bdue[i].first <= cyc) {      // with --mix any one that is due, but in order for each id
      bool older = false; for (size_t k = 0; k < i; k++) if (bdue[k].second == bdue[i].second) older = true;
      if (older) continue;
      bcur = i; if (!mix || (rnd() & 1)) break; }
    t->bvalid = bcur >= 0; if (t->bvalid) { t->bid = bdue[bcur].second; t->bresp = werr && !((bdue[bcur].first + t->bid) & 1) ? 2 + (bdue[bcur].first >> 1 & 1) : 0; }      // the same as long as it waits
    // ---------------------------------------------------------- interrupts
    plic.level(10, uart.irq());
    t->mtime = mt; t->irq_msip = msip & 1; t->irq_mtip = mt >= mtimecmp; t->irq_meip = plic.best(0) != 0; t->irq_seip = plic.best(1) != 0;
    t->eval();
    // ----------------------------------------------------- sample handshakes
    rhold = t->rvalid && !t->rready;
    if (t->rvalid && t->rready) { auto& r = rq[cur]; if (r.beat == r.len) { if (!r.io && (r.addr & ~63ull) == errline && errn) errn--; rq.erase(rq.begin() + cur); cur = -1; } else { r.beat++; if (mix) cur = -1; } }      // with --mix the next beat can belong to another read
    if (t->bvalid && t->bready) {
      auto& w = bdat[bcur]; for (size_t k = 0; k < w.d.size(); k++) if (w.m[k] && w.addr + k < BASE + memsz) mem[w.addr + k - BASE] = w.d[k];
      un.erase(bdue[bcur].second); bdat.erase(bdat.begin() + bcur); bdue.erase(bdue.begin() + bcur); bcur = -1;
    }
    if (t->wvalid && t->wready) {
      auto& w = wq.front(); uint64_t a = (w.addr + w.beat * (1u << w.size)); uint8_t b[16]; memcpy(b, &t->wdata[0], 16);
      if (a >= BASE && mix) for (int k = 0; k < 16; k++) { w.d.push_back(b[k]); w.m.push_back(t->wstrb >> k & 1); }      // in the memory with its answer
      else if (a >= BASE) { uint64_t al = a & ~15ull; for (int k = 0; k < 16; k++) if (t->wstrb >> k & 1) if (al + k < BASE + memsz) mem[al + k - BASE] = b[k]; }
      else { unsigned o = a & 15, nb = 1u << w.size; uint64_t d = 0; for (unsigned k = 0; k < nb; k++) d |= (uint64_t)b[o + k] << (8 * k); if (t->wstrb >> o & 1) { if (cs && !fail && !cs->mmio_wr(a, w.size, d)) fail = true; dev_write(a, w.size, d); } }
      if (t->wlast != (w.beat == w.len)) { printf("AXI: wlast does not match awlen\n"); fail = true; done = true; }
      if (w.beat == w.len) {
        uint64_t ack = mix ? 1 + rnd() % (2 * wlat) : randbp ? 1 + rnd() % 60 : wlat; if (ddr && w.addr >= BASE) { ddr->write(cyc, w.addr - BASE); ack = randbp ? ack + ddr->wack() : ddr->wack(); }
        bdue.push_back({std::max(bdue.empty() || mix ? 0 : bdue.back().first, cyc + ack), w.id}); w.addr &= ~15ull; bdat.push_back(w); wq.pop_front(); } else w.beat++;
    }
    if (t->awvalid && t->awready) {
      // AXI keeps no order between ids: neither two writes of a line nor two writes with one id may be open
      if (un.count(t->awid)) { printf("AXI: write id %u is used again before its answer\n", t->awid); fail = true; }
      if (t->awaddr >= BASE) for (auto& u : un) if (u.second >> 6 == t->awaddr >> 6) { printf("AXI: line %#" PRIx64 " is written with id %u before the write with id %u has ended\n", (uint64_t)t->awaddr, t->awid, u.first); fail = true; }
      if (axi_src(t->awid) == 0) for (auto& r : rq) if (!r.io && axi_src(r.id) == 0 && r.addr >> 6 == t->awaddr >> 6) { printf("AXI: line %#" PRIx64 " is written with id %u while its read with id %u is open\n", (uint64_t)t->awaddr, t->awid, r.id); fail = true; }
      wq.push_back({t->awaddr, t->awlen, t->awsize, t->awid, 0}); un[t->awid] = t->awaddr;
      if (awhold) aw_at = cyc + 1 + rnd() % (awhold + 1);
    }
    if (dma.go) {                                     // in the memory and in its architectural copy; Spike does the same on its own
      dma.go = false; uint64_t s = dma.src - BASE, d = dma.dst - BASE, n = dma.len;
      if (!dma.ok(BASE, memsz)) { printf("DMA: bad copy of %#" PRIx64 " bytes from %#" PRIx64 " to %#" PRIx64 "\n", n, dma.src, dma.dst); fail = true; }
      else {
        // the program has a fence between its cache maintenance and the start: no line may be on its way to the memory
        for (auto& u : un) for (uint64_t x : {s, d}) if (u.second >= BASE && (u.second & ~63ull) - BASE >= x && u.second - BASE < x + n) { printf("DMA: the write of line %#" PRIx64 " has not ended\n", u.second); fail = true; }
        memcpy(mem + d, mem + s, n); memcpy(cm + d, cm + s, n);
        for (uint64_t k = d >> 12; k <= (d + n - 1) >> 12 && n; k++) cpg[k] = true;
      }
    }
    if (t->arvalid && t->arready) {
      for (auto& r : rq) if (r.id == t->arid) { printf("AXI: read id %u is used again before its last beat\n", t->arid); fail = true; }
      if (axi_src(t->arid) == 0) for (auto& u : un) if (u.second >> 6 == t->araddr >> 6) { printf("AXI: line %#" PRIx64 " is read with id %u before the write with id %u has ended\n", (uint64_t)t->araddr, t->arid, u.first); fail = true; }
      RReq r{t->araddr, cyc + lat, t->arlen, t->arsize, t->arburst, t->arid, 0, t->araddr < BASE, 0};
      if (randbp) r.due = cyc + 1 + rnd() % (2 * lat + 1);
      if (r.io) { r.due = cyc + 8; r.iov = dev_ok(r.addr) ? dev_read(r.addr, r.size) : 0; if (r.size < 3) r.iov &= (1ull << (8 << r.size)) - 1; if (cs && !fail && dev_ok(r.addr) && !cs->mmio(r.addr, r.size, r.iov)) fail = true; if (randbp) r.due = cyc + 1 + rnd() % 40; }
      else if (axi_src(r.id) == 1) narI++; else narD++;
      // with random timing, half of the memory reads get the data of now, whatever is written until they are answered
      if (randbp && !r.io && r.addr >= BASE && r.addr < BASE + memsz && rnd() & 1) { const uint8_t* q = mem + ((r.addr - BASE) & ~63ull); r.old.assign(q, q + 64); }
      if (ddr && !r.io && r.addr < BASE + memsz) { r.due = ~0ull; r.seq = ++rseq; ddr->read(cyc, r.addr - BASE, r.seq); }
      rq.push_back(r);
    }
    // --------------------------------------------------------------- commits
    for (int k = 0; k < 4 && !fail; k++) {
      if (!(t->c_v >> k & 1)) break;
      auto b = [k](unsigned x) { return bool(x >> k & 1); };
      Commit c{t->c_pc[k], t->c_wd[k], t->c_inst[k], b(t->c_rdv), b(t->c_fp), b(t->c_rvc), t->c_rd[k], (bool)t->dbg};
      ninst++; lastc = cyc; ncm[k]++; if (!t->dbg) own.commit(c.inst);
      if (bt && cyc >= lf && cyc < lt) {      // one record for every control transfer
        if (brv) { br.next = c.pc; fwrite(&br, sizeof br, 1, bt); }
        // info: 0 conditional, 1 jump, 2 call, 3 return; +4 indirect; +8 compressed; +16 the core predicted it wrong; +32 always,
        // traces of other simulators do not know that
        // (c.inst is the expanded form of a compressed instruction)
        unsigned x = c.inst, rd = x >> 7 & 31, rs = x >> 15 & 31; int ty = -1; auto lk = [](unsigned r) { return r == 1 || r == 5; };
        switch (x & 0x7f) { case 0x63: ty = 0; break; case 0x6f: ty = lk(rd) ? 2 : 1; break; case 0x67: ty = 4 + (lk(rd) ? 2 : lk(rs) ? 3 : 1); }
        if (ty >= 0) ty += (c.rvc ? 8 : 0) + (b(t->c_misp) && ((ty & 7) == 0 || (ty & 4)) ? 16 : 0) + 32;
        brv = ty >= 0; br.pc = c.pc; br.info = ty; br.seq = ninst;
      }
      if (cl && cyc >= lf && cyc < lt) { fprintf(cl, "%" PRIu64 " %d %016" PRIx64 " %08x", cyc, t->prv, c.pc, c.inst); if (c.rdv) fprintf(cl, " %c%d %016" PRIx64, c.fp ? 'f' : 'x', c.rd, c.wd); fputc('\n', cl); }
      if (cs && !cs->commit(c)) fail = true;
    }
    if (cs && !fail && tr_q && t->xtval_v && !cs->xtval(t->mtval, t->stval)) fail = true;     // one cycle after the trap
    tr_q = t->tr_v;
    if (t->tr_v && !fail) { lastc = cyc; if (brv) { br.next = t->tr_epc; fwrite(&br, sizeof br, 1, bt); brv = false; } if (cl && cyc >= lf && cyc < lt) fprintf(cl, "%" PRIu64 " trap %s %d epc %016" PRIx64 "\n", cyc, t->tr_int ? "int" : "exc", t->tr_cause, t->tr_epc); if (cs && !cs->trap(t->tr_int, t->tr_cause, t->tr_epc)) fail = true; }
    if (cs && !fail && dbg_q && !t->dbg && !cs->resume()) fail = true;
    if (cs && !fail && t->dbg_in && !cs->debug(t->tr_epc)) fail = true;
    dbg_q = t->dbg;
    if (t->st_v) {
      nst++; uint64_t a = t->st_pa; cpg[(a - BASE) >> 12] = true; for (int k = 0; k < 8; k++) if (t->st_mask >> k & 1) cm[a + k - BASE] = t->st_data >> (8 * k);
      if (!t->st_mask) memset(cm + ((a & ~63ull) - BASE), 0, 64);     // cbo.zero
      if (e.tohost && a == (e.tohost & ~7ull)) { uint64_t v; memcpy(&v, cm + (e.tohost - BASE), 8);
        if (v) { exit_code = v >> 1; exit_why = "tohost"; } } }
    if (t->wfi_idle) { wfi++; lastc = cyc; }
    for (int k = 0; k < 12; k++) npf[k] += t->perf >> k & 1;
    nsta[t->nstart & 15]++;
    if (!t->dbg) own.cycle(t);
    cprv[t->prv & 3]++;
    // ----------------------------------------------------------------- clock
#ifdef TRACE
    bool wv = fst && cyc >= wf && cyc < wt; if (wv) fst->dump((vluint64_t)(cyc * 10));
#endif
    t->clk = 1; t->eval();
#ifdef TRACE
    if (wv) fst->dump((vluint64_t)(cyc * 10 + 5));
#endif
    t->clk = 0;
    cyc++;
    if (ff && t->wfi_idle) mt += ffn; else if (cyc % tdiv == 0) mt++;
    if (exit_code >= 0) done = true;
    if (fail) { done = true; }
    if (cyc >= maxc) { exit_why = "cycle limit"; done = true; }
    // FENCE.I may have to write the whole data cache back, 1024 lines, four at a time
    if (cyc - lastc > 20000 + 200 * lat + 600 * wlat) { printf("no commit for %" PRIu64 " cycles, last pc %016" PRIx64 "\n", cyc - lastc, (uint64_t)t->c_pc[0]); fail = true; done = true; }
    if (stop_req) { exit_why = "interrupted"; done = true; }
    if (uart.seen) { if (send.empty()) { exit_code = 0; exit_why = "expected text"; done = true; } else if ((size_t)sent < send.size() && cyc >= send_at && uart.rx.size() < 8) { uart.rx.push_back(send[sent++]); send_at = cyc + 20000; } }
    if (use_stdin && (cyc & 0xfff) == 0) { uint8_t b[16]; int n = read(0, b, 16); for (int k = 0; k < n; k++) { if (b[k] == 0x1d) stop_req = 1; else uart.rx.push_back(b[k]); } }
    if (statn && cyc % statn == 0) { double s = std::chrono::duration<double>(std::chrono::steady_clock::now() - T0).count(); fprintf(stderr, "[%" PRIu64 "M cycles, %" PRIu64 "M inst, %.0f kHz, pc %016" PRIx64 "]\n", cyc / 1000000, ninst / 1000000, cyc / s / 1000, (uint64_t)t->c_pc[0]); }
  }
  double s = std::chrono::duration<double>(std::chrono::steady_clock::now() - T0).count();
  if (!own.check(t, events, !gate && jport < 0) && !fail) fail = true;
  t->final();
#ifdef KANATA
  if (kanata_file) {
    kanata_discard();
    bool write_error = ferror(kanata_file);
    if (fclose(kanata_file) != 0 || write_error) {
      fprintf(stderr, "error writing Kanata trace %s\n", kanata_path.c_str());
      fail = true;
    }
  }
#endif
#ifdef TRACE
  if (fst) fst->close();
#endif
  if (cl) fclose(cl);
  if (uart.log) fclose(uart.log);
  if (cs && !fail && exit_code == 0 && !cs->memory(cm, cpg, nst)) fail = true;
  int rc = fail ? 1 : exit_code > 0 ? 1 : (exit_code == 0 ? 0 : (exit_why == "cycle limit" ? 3 : 4));
  printf("%s%s%s (code %d) cycles %" PRIu64 " instructions %" PRIu64 " IPC %.3f\n", uart.ntx && uart.echo ? "\n" : "", rc ? "FAIL: " : "PASS: ", exit_why.empty() ? "stopped" : exit_why.c_str(), exit_code, cyc, ninst, (double)ninst / (cyc - wfi ? cyc - wfi : 1));
  if (gate) printf("clock stopped for %" PRIu64 " cycles\n", ngate);
  if (cs) cs->report();
  if (ddr && (stats || !quiet)) ddr->report(cyc);
  if (stats) {
    static const char* nm[12] = {"I$ misses", "D$ misses", "page walks", "branches/indirect jumps resolved", "mispredicts", "decode redirects", "memory order replays", "load speculation cancels", "decode empty", "rename stalled", "dispatch stalled", "loads started on port 1"};
    for (int k = 0; k < 12; k++) printf("  %-34s %12" PRIu64 "  %.2f/kinst\n", nm[k], npf[k], 1000.0 * npf[k] / (ninst ? ninst : 1));
    printf("  %-34s %12" PRIu64 "\n  %-34s %12" PRIu64 "\n  %-34s %12" PRIu64 "\n", "cycles with 2 or more commits", ncm[1], "cacheable stores", nst, "WFI cycles", wfi);
    printf("  cycles with 1/2/3/4 commits: %" PRIu64 " %" PRIu64 " %" PRIu64 " %" PRIu64 "\n", ncm[0] - ncm[1], ncm[1] - ncm[2], ncm[2] - ncm[3], ncm[3]);
    printf("  cycles with 0 to 9 instructions started:"); for (int k = 0; k <= 9; k++) printf(" %" PRIu64, nsta[k]); printf("\n");
    printf("  cycles in U/S/M: %" PRIu64 " %" PRIu64 " %" PRIu64 "\n  AXI line reads I/D: %" PRIu64 " %" PRIu64 "\n  %.1f s, %.0f kHz\n", cprv[0], cprv[1], cprv[3], narI, narD, s, cyc / s / 1000);
  }
  return rc;
}
