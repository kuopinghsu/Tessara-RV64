// Evaluates a gate-level netlist prepared by gates.py.  T holds one state per bit: uint8_t 0/0xff for a single
// simulation, uint64_t for 64 independent ones.
#pragma once
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>
template <class T> struct Netlist {
  struct Ff { int d, rn, sn, q, qn; };
  struct Run { int f, from, to; };
  std::vector<std::string> iname, oname, fname;
  std::vector<int> in, out, args, dst;
  std::vector<Ff> ff;
  std::vector<Run> run;                 // gates with the same function on one level
  std::vector<T> v, s;                  // nets, states of the flip-flops
  bool tree = false;                    // a reset comes from gates, such as the buffers of a reset tree
  explicit Netlist(const char* path) {
    FILE* f = fopen(path, "r"); int n, ni, no, nf, ng; char b[4096];
    if (!f || fscanf(f, "%d %d %d %d %d", &n, &ni, &no, &nf, &ng) != 5) { fprintf(stderr, "cannot read %s\n", path); exit(1); }
    auto ok = [&](int got, int want) { if (got != want) { fprintf(stderr, "%s: bad line\n", path); exit(1); } };
    int x;
    for (int i = 0; i < ni; i++) { ok(fscanf(f, "%4095s %d", b, &x), 2); iname.push_back(b); in.push_back(x); }
    for (int i = 0; i < no; i++) { ok(fscanf(f, "%4095s %d", b, &x), 2); oname.push_back(b); out.push_back(x); }
    for (int i = 0; i < nf; i++) { Ff r; ok(fscanf(f, "%4095s %d %d %d %d %d", b, &r.d, &r.rn, &r.sn, &r.q, &r.qn), 6); fname.push_back(b); ff.push_back(r); }
    std::vector<char> lv(n, 0); int last = -1, from = 0; std::vector<int> made(n, -1);
    for (int i = 0; i < ng; i++) {
      int t, o, a[6]; ok(fscanf(f, "%d %d %d %d %d %d %d %d", &t, &o, a, a + 1, a + 2, a + 3, a + 4, a + 5), 8);
      bool cut = t != last; for (int k = 0; k < 6; k++) cut |= made[a[k]] >= from;      // an input from this run: next level
      if (cut && i) { run.push_back({last, from, i}); }
      if (cut) { from = i; last = t; }
      made[o] = i; dst.push_back(o); args.insert(args.end(), a, a + 6);
    }
    if (ng) run.push_back({last, from, ng});
    for (const Ff& r : ff) tree |= made[r.rn] >= 0 || made[r.sn] >= 0;
    fclose(f); v.assign(n, 0); v[1] = T(~T(0)); s.assign(nf, 0);
  }
  void comb() {                         // from inputs (v[in[i]]) and states to all nets
    outputs(); gates();                 // with a reset tree the outputs used the reset from before: again, until nothing changes
    for (int k = 0; tree && outputs(); k++) { if (k > 20) { fprintf(stderr, "the resets do not settle\n"); exit(1); } gates(); }
  }
  bool outputs() {                      // of the flip-flops, with asynchronous set and reset; true: one has changed
    bool c = false;
    for (size_t i = 0; i < ff.size(); i++) {
      T q = T((s[i] | T(~v[ff[i].sn])) & v[ff[i].rn]);
      if (ff[i].q >= 0) { c |= v[ff[i].q] != q; v[ff[i].q] = q; }
      if (ff[i].qn >= 0) { c |= v[ff[i].qn] != T(~q); v[ff[i].qn] = T(~q); }
    }
    return c;
  }
  void gates() {
    for (const Run& r : run) {
      const int* a = &args[size_t(r.from) * 6]; const int* d = &dst[r.from]; int n = r.to - r.from; T* v = this->v.data();
#define LOOP(e) for (int i = 0; i < n; i++, a += 6) v[d[i]] = T(e); break;
      switch (r.f) {
#include "gate_cells.h"
        default: fprintf(stderr, "unknown gate function %d\n", r.f); exit(1);
      }
#undef LOOP
    }
  }
  T next(size_t i) const { const Ff& f = ff[i]; return T((v[f.d] | T(~v[f.sn])) & v[f.rn]); }
  void clock() { for (size_t i = 0; i < ff.size(); i++) s[i] = next(i); }
};
