// The synthesised lv_top beside its RTL: called by the wrapper that gates.py generates.  GATES: netlist file.
// GATES_ACTIVITY=file:first:cycles  how often each net changes and how long it is 1 in this window, for syn/platforms/nangate45/pnr/power.tcl; names from GATES.names
// GATES_INIT: 0 starts the registers without reset at zero, any other number is the seed of random values (1).
#include "engine.h"
#include "svdpi.h"
#include <fstream>
#include <random>
static Netlist<uint8_t>* N;
static unsigned long long clocks, from = ~0ull, len;
static std::string act;
static std::vector<uint8_t> old, tog8, one8;
static std::vector<uint32_t> tog, one;
static void flush() { for (size_t i = 0; i < tog8.size(); i++) { tog[i] += tog8[i]; one[i] += one8[i]; tog8[i] = one8[i] = 0; } }
static void count() {                                                     // the nets just before the clock edge
  const uint8_t* v = N->v.data(); uint8_t *o = old.data(), *t = tog8.data(), *h = one8.data(); size_t n = old.size();
  if (clocks > from) for (size_t i = 0; i < n; i++) { t[i] += (v[i] ^ o[i]) & 1; h[i] += v[i] & 1; }
  for (size_t i = 0; i < n; i++) o[i] = v[i];
  if ((clocks - from) % 255 == 0) flush();
  if (clocks != from + len) return;
  flush(); const char* p = getenv("GATES"); std::string g = p ? p : "build/gate/top.txt"; std::ifstream f(g + ".names"); std::ofstream w(act); std::string l;
  w << "cycles " << len << "\n";
  for (size_t i = 0; i < n && std::getline(f, l); i++) if (!l.empty()) w << tog[i] << " " << one[i] << " " << l << "\n";
  for (size_t i; f >> i && std::getline(f, l);) w << tog[i] << " " << one[i] << l << "\n";       // inputs of the memories
  fprintf(stderr, "gates: activity of %llu cycles from cycle %llu in %s\n", len, from, act.c_str());
}
static void report() { fprintf(stderr, "gates: compared with the RTL in %llu cycles\n", clocks); }
static void init() {
  const char *p = getenv("GATES"), *i = getenv("GATES_INIT"); N = new Netlist<uint8_t>(p ? p : "build/gate/top.txt"); atexit(report);
  if (const char* a = getenv("GATES_ACTIVITY")) {
    std::string s(a); size_t k = s.find(':'), m = s.find(':', k + 1); act = s.substr(0, k); from = std::stoull(s.substr(k + 1, m - k - 1)); len = std::stoull(s.substr(m + 1));
    size_t n = N->v.size(); old.assign(n, 0); tog8.assign(n, 0); one8.assign(n, 0); tog.assign(n, 0); one.assign(n, 0);
  }
  int seed = i ? atoi(i) : 1; if (!seed) return;
  std::mt19937 r(seed); for (auto& s : N->s) s = (r() & 1) ? 0xff : 0;            // registers without reset start at random
}
extern "C" void gate_comb(const svBitVecVal* i, svBit, svBitVecVal* o) {
  if (!N) init();
  for (size_t k = 0; k < N->in.size(); k++) if (N->in[k] > 1) N->v[N->in[k]] = (i[k >> 5] >> (k & 31) & 1) ? 0xff : 0;
  N->comb();
  for (size_t k = 0; k < (N->out.size() + 31) >> 5; k++) o[k] = 0;
  for (size_t k = 0; k < N->out.size(); k++) o[k >> 5] |= svBitVecVal(N->v[N->out[k]] & 1) << (k & 31);
}
extern "C" void gate_clk() {
  if (!N) init();
  if (clocks >= from && clocks <= from + len) count();
  N->clock(); clocks++;
}
