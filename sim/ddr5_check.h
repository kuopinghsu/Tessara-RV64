// ============================================================================
// Checker for the commands of a DDR5 model, with the spacing rules written down independently of it, and random traffic.
// Used by ddr5_test.cpp for the controller of ddr5.h and by ramulator_test.cpp for that of Ramulator.
// ============================================================================
#pragma once
#include "ddr5.h"
#include <atomic>
#include <cstring>
#include <map>
#include <thread>
typedef Ddr5::T T;

// tCK for each speed: CL RCD RP RAS WR RTP RRDS RRDL CCDL CCDLW WTRS WTRL RTW
struct Rules { const char* name; int v[13]; };
enum { CL, RCD, RP, RAS, WR, RTP, RRDS, RRDL, CCDL, CCDLW, WTRS, WTRL, RTW };
static const Rules RULES[] = {
  {"3200A", {24, 24, 24, 52, 48, 12, 8, 8, 8, 16, 4, 16, 14}}, {"3200B", {26, 26, 26, 52, 48, 12, 8, 8, 8, 16, 4, 16, 14}}, {"3200C", {28, 28, 28, 52, 48, 12, 8, 8, 8, 16, 4, 16, 14}},
  {"4800A", {34, 34, 34, 77, 72, 18, 8, 12, 12, 24, 6, 24, 14}}, {"4800B", {40, 39, 39, 77, 72, 18, 8, 12, 12, 24, 6, 24, 14}}, {"4800C", {42, 42, 42, 77, 72, 18, 8, 12, 12, 24, 6, 24, 14}},
  {"5600A", {40, 40, 40, 90, 84, 21, 8, 14, 14, 28, 7, 28, 16}}, {"5600B", {46, 45, 45, 90, 84, 21, 8, 14, 14, 28, 7, 28, 16}}, {"5600C", {50, 49, 49, 90, 84, 21, 8, 14, 14, 28, 7, 28, 16}},
  {"6400A", {46, 46, 46, 103, 96, 24, 8, 16, 16, 32, 8, 32, 16}}, {"6400B", {52, 52, 52, 103, 96, 24, 8, 16, 16, 32, 8, 32, 16}}, {"6400C", {56, 56, 56, 103, 96, 24, 8, 16, 16, 32, 8, 32, 16}}};
static double rfc_ns(int gb) { return gb == 8 ? 195 : gb == 16 ? 295 : 410; }

struct Checker {                                                       // one channel; compares each command with all of the last ones
  struct Ev { char k; T t; int rank, bg, ba; int64_t row; bool bus; }; // A R W P F; bus: takes the command bus
  const int* v; int cwl, faw; T rfc, refi; std::vector<Ev> ev; std::map<int, int64_t> open; std::map<int, T> last_ref; int bad = 0; std::string first; uint64_t n = 0, nref = 0;
  bool spare = false; uint64_t extra = 0;                              // spare: a PRE to a bank that is closed or closes by itself is counted, not an error
  void err(const std::string& s, T t) { if (!bad++) first = s + " at " + std::to_string(t); }
  T need(const Ev& p, const Ev& c) {                                   // least distance between two commands
    bool rk = p.rank == c.rank, bg = rk && p.bg == c.bg, bk = bg && p.ba == c.ba; T d = 0; auto is = [&](char a, char b) { return p.k == a && c.k == b; };
    if (is('A', 'A')) d = bk ? v[RAS] + v[RP] : bg ? v[RRDL] : rk ? v[RRDS] : 0;
    if (p.k == 'A' && (c.k == 'R' || c.k == 'W')) d = bk ? v[RCD] : 0;
    if (is('A', 'P')) d = bk ? v[RAS] : 0;
    if (is('P', 'A')) d = bk ? v[RP] : 0;
    if (is('P', 'P') && p.bus && c.bus) d = rk ? 2 : 0;
    if (is('R', 'R')) d = bg ? v[CCDL] : rk ? 8 : 10;
    if (is('W', 'W')) d = bg ? v[CCDLW] : rk ? 8 : 10;
    if (is('R', 'W')) d = v[RTW] + (rk ? 0 : 2);
    if (is('W', 'R')) d = bg ? cwl + 8 + v[WTRL] : rk ? cwl + 8 + v[WTRS] : cwl + 8 + 2 - v[CL];
    if (is('R', 'P')) d = bk ? v[RTP] : 0;
    if (is('W', 'P')) d = bk ? cwl + 8 + v[WR] : 0;
    if (c.k == 'F' && rk) d = p.k == 'P' ? v[RP] : p.k == 'A' ? v[RAS] + v[RP] : p.k == 'F' ? rfc : 0;
    if (is('F', 'A')) d = rk ? rfc : 0;
    auto two = [](const Ev& e) { return e.k == 'A' || e.k == 'R' || e.k == 'W'; };          // these take two cycles; t is the first one, the standard counts from the last
    if (d) d += two(p) - two(c);
    if (p.bus && c.bus) d = std::max<T>(d, p.k == 'P' || p.k == 'F' ? 1 : 2);      // ACT, RD and WR take two cycles of the bus
    return d;
  }
  void prea(T t, int rank) {                                           // one command closes all banks; those that close by themselves have to be ready for it too
    for (size_t i = ev.size(); i-- > 0 && ev[i].t > t - 1200;) { auto& p = ev[i]; if (p.rank == rank && ((p.k == 'R' && t - p.t < v[RTP] + 1) || (p.k == 'W' && t - p.t < cwl + 8 + v[WR] + 1))) err("PREA too early after an access", t); }
    std::vector<int> o; for (auto& b : open) if (b.first / 100 == rank) o.push_back(b.first); bool bus = true; for (int b : o) { add({'P', t, rank, b / 10 % 10, b % 10, 0, bus}, true); bus = false; } }
  void add(const Ev& e, bool all = false) {
    if (spare && e.k == 'P' && e.bus && !all && !open.count(e.rank * 100 + e.bg * 10 + e.ba)) { extra++; return; }
    n++; int four = 0; T dat = e.t + (e.k == 'R' ? v[CL] : cwl);
    for (size_t i = ev.size(); i-- > 0;) { auto& p = ev[i]; if (p.t < e.t - 1200) break;
      if (p.t > e.t && !(p.rank == e.rank && p.bg == e.bg && p.ba == e.ba)) continue;                                              // an auto-precharge that is still to come
      if (e.t - p.t < need(p, e)) err(std::string("rule ") + p.k + " to " + e.k + (p.rank != e.rank ? " other rank" : p.bg != e.bg ? " other group" : p.ba != e.ba ? " same group" : " same bank") + ": " + std::to_string(e.t - p.t) + " instead of " + std::to_string(need(p, e)), e.t);
      if (e.k == 'A' && p.k == 'A' && p.rank == e.rank && ++four == 4 && e.t - p.t < faw) err("four activates", e.t);
      if ((e.k == 'R' || e.k == 'W') && (p.k == 'R' || p.k == 'W')) { T o = p.t + (p.k == 'R' ? v[CL] : cwl); if (dat < o + 8 && o < dat + 8) err("data bus used twice", e.t); } }
    int b = e.rank * 100 + e.bg * 10 + e.ba; auto it = open.find(b); bool is = it != open.end();
    if (e.k == 'A') { if (is) err("ACT to an open bank", e.t); open[b] = e.row; }
    if (e.k == 'R' || e.k == 'W') if (!is || it->second != e.row) err("access to a row that is not open", e.t);
    if (e.k == 'P') open.erase(b);
    if (e.k == 'P' && !e.bus && !all) {                                // the access before it closes the row: a read must not follow a write of this bank too soon
      T rd = -1; for (size_t i = ev.size(); i-- > 0 && ev[i].t > e.t - 1200;) { auto& p = ev[i]; if (p.rank != e.rank || p.bg != e.bg || p.ba != e.ba) continue; if (p.k == 'R' && rd < 0) rd = p.t; if (p.k == 'W') { if (rd >= 0 && rd - p.t < cwl + 8 + v[WR] - v[RTP]) err("rule W to R with auto-precharge", rd); break; } if (p.k == 'A') break; } }
    if (e.k == 'F') { nref++; for (auto& o : open) if (o.first / 100 == e.rank) { err("REF with an open bank", e.t); break; }
      auto l = last_ref.find(e.rank); if (l != last_ref.end() && e.t - l->second > refi + 1500) err("REF too late", e.t); last_ref[e.rank] = e.t; }
    size_t i = ev.size(); while (i > 0 && ev[i - 1].t > e.t) i--; ev.insert(ev.begin() + i, e);                                      // auto-precharges are reported ahead of time
    if (ev.size() > 20000) ev.erase(ev.begin(), ev.begin() + 10000);
  }
};
static thread_local uint64_t seed = 1; static uint64_t rnd() { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return seed; }
struct Result { int bad = 0; std::string first; uint64_t cmds = 0, reads = 0, extra = 0; bool lost = false; };

// random traffic in phases: streams, random lines, few banks, many writes, pauses
template <class F> static void parallel(int n, F f) {                    // f(0) to f(n - 1) on four threads
  std::atomic<int> next{0}; std::vector<std::thread> t; for (int i = 0; i < 4; i++) t.emplace_back([&] { for (int k; (k = next++) < n;) f(k); }); for (auto& x : t) x.join(); }
typedef std::function<void(const std::string&, T, const Ddr5::Loc&)> Tap;
static Result traffic(Ddr5& d, const Rules& r, uint64_t cycles, const Tap& tap = nullptr) {
  std::vector<Checker> ck(d.c.ch);
  for (auto& k : ck) { k.v = r.v; k.cwl = r.v[CL] - 2; k.faw = d.c.width == 8 ? 32 : 40; int ps = 2000000 / d.c.rate; k.rfc = T(rfc_ns(d.c.gb) * 997 / ps) + 1; k.refi = 3900000 / ps; k.spare = d.c.model != "own"; }
  d.trace = [&](const char* n, T t, const Ddr5::Loc& a) { auto& k = ck[a.ch]; std::string s = n; int rank = a.rank; if (tap) tap(s, t, a);
    if (s == "PREA") k.prea(t, rank);
    else k.add({s == "ACT" ? 'A' : s == "RD" ? 'R' : s == "WR" ? 'W' : s == "REF" ? 'F' : 'P', t, rank, a.bg, a.ba, a.row, s != "AP"}); };
  std::map<uint64_t, uint64_t> open; uint64_t tag = 0, base = 0, str = 0; int kind = 0; uint64_t until = 0, cyc = 0; Result q;
  auto drain = [&] { for (auto& x : d.done) { auto i = open.find(x.first); if (i == open.end() || x.second < i->second) q.lost = true; else open.erase(i); } d.done.clear(); };
  for (; cyc < cycles; cyc++) {
    if (cyc >= until) { kind = rnd() % 7; until = cyc + 200 + rnd() % 3000; base = (rnd() & 0xffffff) << 12; str = 0; }
    int want = kind == 6 ? (rnd() % 400 == 0) : kind == 5 ? rnd() % 3 == 0 : 1;
    if (want) { uint64_t a = kind == 0 ? base + 64 * str++ : kind == 1 ? (rnd() & 0xfffffff) << 6 : kind == 2 ? base + ((rnd() & 3) << 20) + ((rnd() & 63) << 6) * d.c.ch * 8 : kind == 3 ? base + 64 * (rnd() & 255) : (rnd() & 0x3ffff) << 6;
      bool w = kind == 4 ? rnd() % 4 != 0 : kind == 0 ? false : rnd() % 3 == 0;
      if (w ? d.wr_room(0) : d.rd_room()) { if (w) d.write(cyc, a); else { d.read(cyc, a, tag); open[tag++] = cyc; } } }
    d.tick(cyc); drain(); }
  for (uint64_t e = cyc + 40000; cyc < e && (d.busy() || !open.empty()); cyc++) { d.tick(cyc); drain(); }
  if (!open.empty() || d.busy()) q.lost = true;
  q.reads = tag; for (auto& k : ck) { q.cmds += k.n; q.extra += k.extra; if (k.bad && !q.bad) q.first = k.first; q.bad += k.bad; if (d.c.refresh == "on" && (int64_t)k.nref < ((int64_t)cycles * d.c.rate / (2 * d.c.clk) / k.refi - 2) * d.c.ranks) { q.bad++; if (q.first.empty()) q.first = "too few refreshes"; } }
  d.trace = nullptr; return q;
}
static const Rules& rules(const std::string& s) { for (auto& r : RULES) if (s == r.name) return r; exit(2); }
static uint64_t one(Ddr5& d, uint64_t& cyc, uint64_t pa) {              // latency of a single read
  d.read(cyc, pa, 1); uint64_t c0 = cyc; while (d.done.empty()) d.tick(++cyc); uint64_t l = d.done[0].second - c0; d.done.clear(); cyc += 400; d.tick(cyc - 1); return l; }
static double stream(Ddr5& d, int mode, uint64_t end = 200000) {                            // GB/s of a stream: 0 reads, 1 writes, 2 a new row of one bank each time, 3 reads of one row
  uint64_t t = 0, n = 0, tag = 0, a = 0;
  for (; t < end; t++) { while (mode == 1 ? d.wr_room(0) : d.rd_room()) { uint64_t pa = mode == 2 ? (a++) << 19 : mode == 3 ? 64 * (a++ & 63) : 64 * a++; if (mode == 1) { d.write(t, pa); n++; } else d.read(t, pa, tag++); } d.tick(t); n += d.done.size(); d.done.clear(); }
  return n * 64.0 / (double(end) / d.c.clk * 1e-6) / 1e9; }
static double load(Ddr5& d, int open, uint64_t end = 200000) {                             // GB/s of random lines, one write for two reads, sent in order, with this many reads under way
  std::vector<uint64_t> back; uint64_t t = 0, n = 0, tag = 0, pa = 0; int out = 0, kind = -1; seed = 4711;      // random lines, one write for two reads, sent in order
  for (; t < end; t++) { d.tick(t); for (auto& x : d.done) back.push_back(x.second); d.done.clear(); for (size_t k = 0; k < back.size();) if (back[k] <= t) { out--; n++; back[k] = back.back(); back.pop_back(); } else k++;
    if (kind < 0) { kind = rnd() % 3 == 0; pa = uint64_t(rnd() & 0xfffff) << 6; }
    if (kind ? d.wr_room(0) : out < open && d.rd_room()) { if (kind) { d.write(t, pa); n++; } else { d.read(t, pa, tag++); out++; } kind = -1; } }
  return n * 64.0 / (end / (d.c.clk * 1e6)) / 1e9; }
