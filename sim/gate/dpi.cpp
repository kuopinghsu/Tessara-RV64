// The synthesised lv_top beside its RTL: called by the wrapper that gates.py generates.  GATES: netlist file.
// GATES_INIT: 0 starts the registers without reset at zero, any other number is the seed of random values (1).
#include "engine.h"
#include "svdpi.h"
#include <random>
static Netlist<uint8_t>* N;
static unsigned long long clocks;
static void report() { fprintf(stderr, "gates: compared with the RTL in %llu cycles\n", clocks); }
static void init() {
  const char *p = getenv("GATES"), *i = getenv("GATES_INIT"); N = new Netlist<uint8_t>(p ? p : "build/gate/top.txt"); atexit(report);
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
extern "C" void gate_clk() { if (!N) init(); N->clock(); clocks++; }
