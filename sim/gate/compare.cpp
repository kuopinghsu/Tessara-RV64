// Compares two gate-level netlists with the same flip-flops: from random states and inputs, the next state of every
// flip-flop, every output and every memory input must agree.      usage: cmpgates a.txt b.txt [rounds of 64 states] [seed]
#include "engine.h"
#include <random>
#include <unordered_map>
int main(int n, char** a) {
  if (n < 3) { fprintf(stderr, "usage: cmpgates a.txt b.txt [rounds] [seed]\n"); return 2; }
  Netlist<uint64_t> A(a[1]), B(a[2]); int rounds = n > 3 ? atoi(a[3]) : 1000, bad = 0; std::mt19937_64 r(n > 4 ? atoi(a[4]) : 1);
  auto match = [&](const char* what, const std::vector<std::string>& x, const std::vector<std::string>& y) {
    std::unordered_map<std::string, int> m; for (size_t i = 0; i < y.size(); i++) m[y[i]] = int(i);
    std::vector<int> t; for (auto& s : x) { auto i = m.find(s); if (i == m.end()) { if (bad++ < 10) printf("only in %s: %s %s\n", a[1], what, s.c_str()); t.push_back(-1); } else { t.push_back(i->second); m.erase(i); } }
    for (auto& i : m) if (bad++ < 10) printf("only in %s: %s %s\n", a[2], what, i.first.c_str());
    return t; };
  auto fi = match("input", A.iname, B.iname), fo = match("output", A.oname, B.oname), ff = match("flip-flop", A.fname, B.fname);
  if (bad) { printf("%d names without a partner\n", bad); return 1; }
  std::vector<char> df(A.ff.size()), dout(A.out.size()); size_t live = 0; std::vector<uint64_t> one(A.ff.size(), 0), zero(A.ff.size(), 0);
  for (int k = 0; k < rounds; k++) {
    int dens = int(r() % 5);                                      // share of ones: 1/8 1/4 1/2 3/4 7/8
    auto rnd = [&] { uint64_t x = r(), y = r(), z = r(); return dens == 0 ? x & y & z : dens == 1 ? x & y : dens == 2 ? x : dens == 3 ? x | y : x | y | z; };
    for (size_t i = 0; i < A.in.size(); i++) { uint64_t x = A.iname[i] == "rst_n[0]" ? r() | r() | r() | r() : rnd(); if (A.in[i] > 1) A.v[A.in[i]] = x; if (B.in[fi[i]] > 1) B.v[B.in[fi[i]]] = x; }
    for (size_t i = 0; i < A.ff.size(); i++) A.s[i] = B.s[ff[i]] = rnd();
    A.comb(); B.comb();
    for (size_t i = 0; i < A.ff.size(); i++) { uint64_t x = A.next(i); if (x != B.next(ff[i])) df[i] = 1; one[i] |= x; zero[i] |= ~x; }
    for (size_t i = 0; i < A.out.size(); i++) if (A.v[A.out[i]] != B.v[B.out[fo[i]]]) dout[i] = 1;
  }
  for (size_t i = 0; i < df.size(); i++) { live += one[i] && zero[i]; if (df[i] && bad++ < 20) printf("differs: flip-flop %s\n", A.fname[i].c_str()); }
  for (size_t i = 0; i < dout.size(); i++) if (dout[i] && bad++ < 20) printf("differs: output %s\n", A.oname[i].c_str());
  printf("%zu flip-flops (%zu of them saw both values), %zu outputs, %lld states: %d differences\n", df.size(), live, dout.size(), 64LL * rounds, bad);
  return bad != 0;
}
