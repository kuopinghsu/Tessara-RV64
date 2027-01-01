// ============================================================================
// DDR5 SDRAM with its memory controller, timing only: the testbench keeps the data.
//
// One channel is a 32-bit half of a DIMM; a burst of 16 is one cache line of 64 bytes.  The controller holds a read and a write
// queue for each channel, serves row hits first, then the oldest request, collects writes and drains them in groups.  Every command
// (ACT, RD, WR, PRE, REF) obeys the spacing rules of the standard; sim/ddr5_test.cpp checks that with rules of its own.
//
// Timing values: JESD79-5 as published in Ramulator 2.1 (python/ramulator/dram/ddr5.py) and gem5 (dram_interfaces/ddr5.py).
// ACT, RD and WR take two cycles of the command bus, PRE and REF one.  Times are those of the first cycle; the standard measures
// from the last one, hence the +1 and -1 between commands of different length.
//
// sim/ramulator.cpp is the default controller (model=ramulator); model=own keeps the controller in this file. sim/ramulator_test.cpp compares them.
// Not modelled: same-bank refresh, postponed refreshes, refresh management (RFM), power-down, CRC, ECC scrubbing, command bus parity.
// ============================================================================
#pragma once
#include <algorithm>
#include <cinttypes>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <functional>
#include <string>
#include <utility>
#include <vector>

struct Ddr5 {
  typedef int64_t T;                                                   // time in cycles of the memory clock (tCK, two transfers)
  // ------------------------------------------------------------------------------------------------------------ parameters
  struct Cfg {
    int rate = 4800; char bin = 'B'; int cl = 0, rcd = 0, rp = 0;      // MT/s, speed bin; latencies in tCK, 0: from the bin
    int clk = 600;                                                     // clock of the core and the AXI bus, MHz
    int ch = 2, ranks = 1, gb = 16, width = 8;                         // 32-bit channels, ranks, density of a device in Gbit, x8 or x16
    int rq = 32, wq = 32, whi = 24, wlo = 8;                           // queue entries for each channel; writes are drained from whi down to wlo
    double front = 10, back = 15, idle = 50, starve = 500;             // ns: request path, answer path, no reads before writes start, a read that waits longer is not overtaken any more in its bank
    std::string page = "open", map = "bg", refresh = "on", model = "ramulator"; bool hash = true, chhash = false;
  } c; std::string given;                                              // names of the parameters that were set
  static const char* help() {
    return "speed (4800B; 3200, 4800, 5600 or 6400 with A, B or C), clk (600, MHz of the core), ch (2), ranks (1), gb (16), width (8), cl, rcd, rp (from the speed, tCK),\n"
           "  page (open, closed), map (bg, row, bank), hash (1), chhash (0, channel from all address bits), refresh (on, off), rq (32), wq (32), whi (24), wlo (8), front (10 ns), back (15 ns), idle (50 ns), starve (500 ns),\n"
           "  model (ramulator, own: Ramulator 2 by default, in simulators built with RAMULATOR=1; own is the controller of ddr5.h, with cl, rcd, rp, idle and starve)";
  }
  // spacing rules in tCK
  int CL, CWL, RCD, RP, RAS, RC, WR, RTP, RRDS, RRDL, FAW, CCDS, CCDL, CCDLW, WTRS, WTRL, RTW, RFC, REFI; static const int BL = 8, CS = 2, PPD = 2;
  int nbg, nba, nbk; T fidle, fstarve; uint64_t cfront, cback;

  static bool latencies(int rate, char bin, int& cl, int& rcd) {       // CL and tRCD = tRP
    static const int t[][7] = {{3200, 24, 24, 26, 26, 28, 28}, {4800, 34, 34, 40, 39, 42, 42}, {5600, 40, 40, 46, 45, 50, 49}, {6400, 46, 46, 52, 52, 56, 56}};
    for (auto& r : t) if (r[0] == rate && bin >= 'A' && bin <= 'C') { cl = r[1 + 2 * (bin - 'A')]; rcd = r[2 + 2 * (bin - 'A')]; return true; }
    return false;
  }
  // ns to tCK with the rounding rule of the standard: tCK in whole picoseconds, 0.3 % tolerance, then up
  int nck(double ns, int least = 1) const { int tck = 2000000 / c.rate; return std::max(least, int(ns * 997 / tck) + 1); }
  static void bad(const std::string& s) { fprintf(stderr, "--ddr5: %s\nvalues: %s\n", s.c_str(), help()); exit(2); }

  void parse(const std::string& s) {                                   // "5600B,clk=1000,ch=1"
    size_t at = 0;
    while (at < s.size()) {
      size_t e = s.find(',', at); if (e == std::string::npos) e = s.size();
      std::string kv = s.substr(at, e - at); at = e + 1; if (kv.empty() || kv == "on") continue;
      size_t q = kv.find('='); std::string k = q == std::string::npos ? "speed" : kv.substr(0, q), v = q == std::string::npos ? kv : kv.substr(q + 1); given += " " + k + " ";
      char* end; double d = strtod(v.c_str(), &end); bool num = !v.empty() && !*end;
      if (k == "speed") { c.rate = strtol(v.c_str(), &end, 10); if (*end) c.bin = *end++ & ~32; if (*end || end == v.c_str()) bad("unknown speed '" + v + "'"); continue; }
      if (k == "page") { c.page = v; continue; } if (k == "map") { c.map = v; continue; } if (k == "refresh") { c.refresh = v; continue; } if (k == "model") { c.model = v; continue; }
      if (!num) bad("'" + kv + "' needs a number");
      struct { const char* n; int* i; double* f; } t[] = {{"clk", &c.clk, 0}, {"ch", &c.ch, 0}, {"ranks", &c.ranks, 0}, {"gb", &c.gb, 0}, {"width", &c.width, 0}, {"cl", &c.cl, 0}, {"rcd", &c.rcd, 0}, {"rp", &c.rp, 0},
        {"rq", &c.rq, 0}, {"wq", &c.wq, 0}, {"whi", &c.whi, 0}, {"wlo", &c.wlo, 0}, {"front", 0, &c.front}, {"back", 0, &c.back}, {"idle", 0, &c.idle}, {"starve", 0, &c.starve}};
      bool ok = k == "hash" || k == "chhash"; if (k == "hash") c.hash = d != 0; if (k == "chhash") c.chhash = d != 0;
      for (auto& p : t) if (k == p.n) { ok = true; if (p.i) { *p.i = int(d); if (*p.i != d) bad("'" + kv + "' needs a whole number"); } else *p.f = d; }
      if (!ok) bad("unknown parameter '" + k + "'");
    }
  }
  void setup() {
    auto two = [](int v, int lo, int hi) { return v >= lo && v <= hi && !(v & (v - 1)); };
    int cl = c.cl, rcd = c.rcd; if (!latencies(c.rate, c.bin, cl, rcd) && !(c.cl && c.rcd && c.rate >= 3200 && c.rate <= 8800)) bad("no such speed (others need cl, rcd and rp)");
    CL = c.cl ? c.cl : cl; RCD = c.rcd ? c.rcd : rcd; RP = c.rp ? c.rp : RCD;
    if (CL < 12 || CL > 90 || RCD < 1 || RP < 1) bad("cl, rcd or rp out of range");
    if (c.clk < 1 || c.clk > 10000) bad("clk must be 1 to 10000 MHz");
    if (!two(c.ch, 1, 16) || !two(c.ranks, 1, 4)) bad("ch must be 1, 2, 4, 8 or 16 and ranks 1, 2 or 4");
    if ((c.width != 8 && c.width != 16) || (c.gb != 8 && c.gb != 16 && c.gb != 24 && c.gb != 32)) bad("width must be 8 or 16, gb 8, 16, 24 or 32");
    if ((c.page != "open" && c.page != "closed") || (c.map != "bg" && c.map != "row" && c.map != "bank") || (c.refresh != "on" && c.refresh != "off")) bad("wrong page, map or refresh");
    if (c.rq < 1 || c.wq < 9 || c.whi > c.wq || c.whi < 1 || c.wlo >= c.whi || c.wlo < 0) bad("rq must be at least 1, wq 9, and 0 <= wlo < whi <= wq");
    if (c.front < 0 || c.back < 0 || c.idle < 0 || c.starve < 0) bad("times must not be negative");
    CWL = CL - 2; RAS = nck(32); RC = RAS + RP; WR = nck(30); RTP = nck(7.5, 12); RRDS = 8; RRDL = nck(5, 8);
    FAW = c.width == 8 ? 32 : 40;                                      // pages of 1 and 2 KiB
    CCDS = 8; CCDL = nck(5, 8); CCDLW = nck(10, 16);                   // x8 and x16 write whole words of the on-die ECC, no read-modify-write
    WTRS = nck(2.5, 4); WTRL = nck(10, 16);
    RTW = CL - CWL + BL + 2 + (c.rate > 4800 ? 4 : 2);                 // the preamble and the postamble of the strobe
    RFC = nck(c.gb == 8 ? 195 : c.gb == 16 ? 295 : 410); REFI = int(3900000LL / (2000000 / c.rate));
    nbg = c.width == 8 ? 8 : 4; nba = c.gb == 8 ? 2 : 4; nbk = nbg * nba;
    fidle = nck(c.idle); fstarve = nck(c.starve); cfront = cyc_ns(c.front); cback = cyc_ns(c.back);
    chan.assign(c.ch, Chan()); for (auto& h : chan) { h.rk.assign(c.ranks, Rank()); for (size_t r = 0; r < h.rk.size(); r++) { auto& k = h.rk[r];
      k.bk.assign(nbk, Bank()); k.act_bg.assign(nbg, 0); k.rd_bg.assign(nbg, 0); k.wr_bg.assign(nbg, 0); k.ref_due = REFI + T(REFI) * r / c.ranks; } }
  }
  explicit Ddr5(const std::string& s = "") { parse(s); setup(); }
  virtual ~Ddr5() {}
  typedef Ddr5* (*Maker)(const std::string&);
  static Maker& other() { static Maker m = nullptr; return m; }         // set by sim/ramulator.cpp where it is linked
  static Ddr5* make(const std::string& s) {                             // the model that the parameters ask for
    Ddr5* d = new Ddr5(s); if (d->c.model == "own") return d;
    if (d->c.model != "ramulator") bad("unknown model '" + d->c.model + "'");
    delete d; if (!other()) bad("this simulator was built without Ramulator, build it with RAMULATOR=1"); return other()(s); }
  std::string describe() const {
    char b[300]; snprintf(b, sizeof b, "DDR5-%d CL%d-%d-%d, %d x 32 bit, %d rank%s of x%d %d Gbit devices, %s page, map %s%s, refresh %s; core %d MHz", c.rate, CL, RCD, RP, c.ch, c.ranks, c.ranks > 1 ? "s" : "",
      c.width, c.gb, c.page.c_str(), c.map.c_str(), c.hash && c.chhash ? " and channel hashed" : c.hash ? " hashed" : c.chhash ? " channel hashed" : "", c.refresh.c_str(), c.clk); return c.model == "own" ? b : std::string(b) + "; controller of Ramulator 2";
  }

  // ---------------------------------------------------------------------------------------------------- times of core and memory
  T tick_of(uint64_t cyc) const { return T(cyc * uint64_t(c.rate) / (2 * uint64_t(c.clk))); }                            // last memory clock edge up to the core cycle
  uint64_t cyc_of(T t) const { return (uint64_t(t) * 2 * c.clk + c.rate - 1) / c.rate; }                                 // first core cycle at or after the memory clock edge
  uint64_t cyc_ns(double ns) const { return uint64_t(ns * c.clk / 1000 + 0.999999); }
  double ns_of(double cyc) const { return cyc * 1000 / c.clk; }

  // ----------------------------------------------------------------------------------------------------------------- addresses
  struct Loc { int ch, rank, bg, ba; int64_t row; int col; };
  static int lg(int v) { int n = 0; while (v >> (n + 1)) n++; return n; }
  Loc where(uint64_t pa) const {                                       // rows are 4 KiB in each channel: 64 lines
    uint64_t l = pa >> 6; auto take = [&](int bits) { int v = int(l & ((1u << bits) - 1)); l >>= bits; return v; }; Loc a; a.ch = take(lg(c.ch));
    if (c.chhash && c.ch > 1) for (uint64_t u = l; u; u >>= lg(c.ch)) a.ch ^= int(u & (c.ch - 1));                       // steps of an even number of lines use all channels too
    if (c.map == "row") { a.col = take(6); a.bg = take(lg(nbg)); a.ba = take(lg(nba)); }
    else if (c.map == "bank") { a.bg = take(lg(nbg)); a.ba = take(lg(nba)); a.col = take(6); }
    else { a.bg = take(lg(nbg)); a.col = take(6); a.ba = take(lg(nba)); }
    a.rank = take(lg(c.ranks)); a.row = int64_t(l);
    if (c.hash) { a.bg ^= int(a.row) & (nbg - 1); a.ba ^= int(a.row >> lg(nbg)) & (nba - 1); }                          // rows that follow each other in one bank move to others
    return a;
  }

  // --------------------------------------------------------------------------------------------------------------------- state
  struct Bank { int64_t row = -1; T act = 0, pre = 0, cas = 0, rda = 0; };                                            // open row, earliest times of the commands; rda: read with auto-precharge
  struct Rank { std::vector<Bank> bk; std::vector<T> act_bg, rd_bg, wr_bg; T act = 0, rd = 0, wr = 0, faw[4] = {-1000, -1000, -1000, -1000}, ref_due = 0; int fp = 0; };
  struct Req { uint64_t line, tag, cyc; Loc a; T in; int how; };       // how: 0 row hit, 1 bank was closed, 2 another row was open
  struct Chan { std::vector<Rank> rk; std::vector<Req> rd, wr; T cmd = 0, pre = 0, last_rd = 0, now = 0; bool drain = false, forced = false; };
  std::vector<Chan> chan; std::vector<std::pair<uint64_t, uint64_t>> done;                                              // finished reads: tag, core cycle of the first beat
  std::function<void(const char*, T, const Loc&)> trace;                // every command, for the test
  struct { uint64_t rd = 0, wr = 0, fwd = 0, merged = 0, how[3] = {}, act = 0, ref = 0, lat = 0, latmax = 0, turns = 0, bus = 0; } st;

  // --------------------------------------------------------------------------------------------------- requests from the AXI side
  virtual bool rd_room() const { for (auto& h : chan) if ((int)h.rd.size() >= c.rq) return false; return true; }
  virtual bool wr_room(size_t under_way) const { for (auto& h : chan) if (h.wr.size() + under_way >= (size_t)c.wq) return false; return true; }
  uint64_t wack() const { return std::max<uint64_t>(cfront, 1); }       // a write is answered as soon as the controller has it
  virtual void read(uint64_t cyc, uint64_t pa, uint64_t tag) {
    Loc a = where(pa); auto& h = chan[a.ch]; st.rd++;
    for (auto& w : h.wr) if (w.line == pa >> 6) { st.fwd++; finish(cyc, tag, cyc + cfront + cback); return; }             // still in the write queue
    h.rd.push_back({pa >> 6, tag, cyc, a, tick_of(cyc + cfront), 0});
  }
  virtual void write(uint64_t cyc, uint64_t pa) {
    Loc a = where(pa); auto& h = chan[a.ch]; st.wr++;
    for (auto& w : h.wr) if (w.line == pa >> 6) { st.merged++; return; }
    h.wr.push_back({pa >> 6, 0, cyc, a, tick_of(cyc + cfront), 0});
  }
  void finish(uint64_t from, uint64_t tag, uint64_t due) { st.lat += due - from; st.latmax = std::max(st.latmax, due - from); done.push_back({tag, due}); }

  // -------------------------------------------------------------------------------------------------------------------- commands
  void say(const char* n, T t, const Loc& a) const { if (trace) trace(n, t, a); }
  void activate(Chan& h, const Loc& a, T t) {
    auto& r = h.rk[a.rank]; auto& b = r.bk[a.bg * nba + a.ba]; b.row = a.row; b.cas = t + RCD; b.pre = t + 1 + RAS; b.act = t + RC;
    r.act = t + RRDS; r.act_bg[a.bg] = t + RRDL; r.faw[r.fp] = t; r.fp = (r.fp + 1) & 3; h.cmd = t + 2; st.act++; say("ACT", t, a);
  }
  void precharge(Chan& h, const Loc& a, T t) { auto& b = h.rk[a.rank].bk[a.bg * nba + a.ba]; b.row = -1; b.act = std::max(b.act, t + RP - 1); h.pre = t + PPD; h.cmd = t + 1; say("PRE", t, a); }
  void access(Chan& h, const Req& q, bool wr, T t, bool close) {
    const Loc& a = q.a; auto up = [](T& x, T v) { if (x < v) x = v; };
    for (int k = 0; k < c.ranks; k++) { auto& r = h.rk[k]; bool same = k == a.rank;
      if (wr) { up(r.wr, t + (same ? CCDS : BL + CS)); up(r.rd, same ? t + CWL + BL + WTRS : t + CWL + BL + CS - CL); }
      else { up(r.rd, t + (same ? CCDS : BL + CS)); up(r.wr, t + RTW + (same ? 0 : CS)); } }
    auto& r = h.rk[a.rank]; auto& b = r.bk[a.bg * nba + a.ba];
    if (wr) { up(r.wr_bg[a.bg], t + CCDLW); up(r.rd_bg[a.bg], t + CWL + BL + WTRL); up(b.pre, t + 1 + CWL + BL + WR); up(b.rda, t + CWL + BL + WR - RTP); }
    else { up(r.rd_bg[a.bg], t + CCDL); up(r.wr_bg[a.bg], t + RTW); up(b.pre, t + 1 + RTP); finish(q.cyc, q.tag, cyc_of(t + 1 + CL + BL) + cback); }
    h.cmd = t + 2; st.how[q.how]++; st.bus += BL; say(wr ? "WR" : "RD", t, a);
    if (close) { b.row = -1; up(b.act, b.pre + RP - 1); say("AP", b.pre, a); }                                                // with auto-precharge
  }
  bool refresh(Chan& h, T t) {                                          // true: a command was given
    int me = int(&h - chan.data());
    for (int k = 0; k < c.ranks; k++) { auto& r = h.rk[k]; if (t < r.ref_due) continue;
      T pre = 0, act = 0; bool open = false; for (auto& b : r.bk) { open |= b.row >= 0; pre = std::max(pre, b.pre); act = std::max(act, b.act); }
      if (open) {                                                       // one command closes all banks
        if (t < pre || t < h.pre) continue;
        for (auto& b : r.bk) if (b.row >= 0) { b.row = -1; b.act = std::max(b.act, t + RP - 1); }
        h.pre = t + PPD; h.cmd = t + 1; say("PREA", t, {me, k, 0, 0, 0, 0}); return true; }
      if (t < act + 1) continue;
      for (auto& b : r.bk) b.act = t + RFC - 1;
      r.ref_due += REFI; h.cmd = t + 1; st.ref++; say("REF", t, {me, k, 0, 0, 0, 0}); return true; }
    return false;
  }
  void step(Chan& h, T t) {                                             // at most one command
    if (t < h.cmd) return;
    if (c.refresh == "on" && refresh(h, t)) return;
    bool reads = false; for (auto& q : h.rd) if (q.in <= t) { reads = true; break; }
    size_t nw = 0; for (auto& q : h.wr) nw += q.in <= t;
    if (reads) h.last_rd = t;
    if (h.drain ? !nw || (reads && (!h.forced || (int)nw <= c.wlo)) : (int)nw >= c.whi || (nw && !reads && t - h.last_rd >= fidle)) { h.drain = !h.drain; h.forced = (int)nw >= c.whi; st.turns++; }
    auto& qs = h.drain ? h.wr : h.rd; bool wr = h.drain;
    if (h.drain ? !nw : !reads) return;
    auto blocked = [&](const Req& q) { return q.in > t || (c.refresh == "on" && t >= h.rk[q.a.rank].ref_due); };
    size_t n = qs.size(); uint64_t first[4] = {}, held[4] = {};          // held: banks whose oldest read has waited too long for another row; the open one gets no more accesses
    if (!wr) for (size_t i = 0; i < n && t - qs[i].in > fstarve; i++) { auto& a = qs[i].a; int k = a.bg * nba + a.ba; if (first[a.rank] >> k & 1) continue;
      first[a.rank] |= 1ull << k; if (h.rk[a.rank].bk[k].row != a.row) held[a.rank] |= 1ull << k; }
    for (size_t i = 0; i < n; i++) { auto& q = qs[i]; if (blocked(q)) continue;
      auto& r = h.rk[q.a.rank]; auto& b = r.bk[q.a.bg * nba + q.a.ba];
      if (b.row != q.a.row || (held[q.a.rank] >> (q.a.bg * nba + q.a.ba) & 1) || t < b.cas || t < (wr ? r.wr : r.rd) || t < (wr ? r.wr_bg : r.rd_bg)[q.a.bg]) continue;
      bool more = c.page == "open"; for (auto* o : {&h.rd, &h.wr}) for (auto& p : *o) if (&p != &q && p.a.rank == q.a.rank && p.a.bg == q.a.bg && p.a.ba == q.a.ba && p.a.row == q.a.row) more = true;
      if (!wr && t < b.rda) more = true;                                // too soon after a write to close by itself: the row stays open
      Req x = q; qs.erase(qs.begin() + i); access(h, x, wr, t, !more); return; }
    uint64_t seen[4] = {};                                              // only the oldest request of a bank opens and closes rows
    for (size_t i = 0; i < n; i++) { auto& q = qs[i]; if (blocked(q)) continue;
      auto& r = h.rk[q.a.rank]; int k = q.a.bg * nba + q.a.ba; auto& b = r.bk[k]; if (seen[q.a.rank] >> k & 1) continue; seen[q.a.rank] |= 1ull << k;
      if (b.row == q.a.row) continue;
      if (b.row < 0) { if (t >= b.act && t >= r.act && t >= r.act_bg[q.a.bg] && t >= r.faw[r.fp] + FAW) { q.how = std::max(q.how, 1); activate(h, q.a, t); return; } continue; }
      bool used = false; for (size_t j = 0; j < n && !(held[q.a.rank] >> k & 1); j++) { auto& p = qs[j]; if (p.in <= t && p.a.rank == q.a.rank && p.a.bg == q.a.bg && p.a.ba == q.a.ba && p.a.row == b.row) used = true; }
      if (!used && t >= b.pre && t >= h.pre) { q.how = 2; precharge(h, q.a, t); return; } }
  }
  virtual void tick(uint64_t cyc) {                                             // everything up to this core cycle
    T end = tick_of(cyc);
    for (auto& h : chan) {
      T t = h.now;
      while (t <= end) {
        if (h.rd.empty() && h.wr.empty()) {                             // only refreshes are left
          T n = end + 1; if (c.refresh == "on") for (auto& r : h.rk) n = std::min(n, r.ref_due); t = std::max(t, n); if (t > end) break; }
        step(h, t); t++; }
      h.now = t; }
  }
  virtual bool busy() const { for (auto& h : chan) if (!h.rd.empty() || !h.wr.empty()) return true; return false; }

  void report(uint64_t cyc) const {
    double n = st.rd ? st.rd : 1, k = st.how[0] + st.how[1] + st.how[2]; if (!k) k = 1; double s = cyc / (c.clk * 1e6), gb = (st.rd + st.wr) * 64 / 1e9 / (s > 0 ? s : 1);
    printf("  %s\n", describe().c_str());
    printf("  line reads %" PRIu64 ", writes %" PRIu64 "; row hits %.1f %%, bank closed %.1f %%, row conflicts %.1f %%; from the write queue %" PRIu64 "; refreshes %" PRIu64 "\n", st.rd, st.wr, 100 * st.how[0] / k, 100 * st.how[1] / k, 100 * st.how[2] / k, st.fwd, st.ref);
    printf("  read latency on the bus: mean %.1f cycles (%.1f ns), longest %" PRIu64 " (%.1f ns); %.2f GB/s of %.1f GB/s\n", st.lat / n, ns_of(st.lat / n), st.latmax, ns_of(st.latmax), gb, c.rate * 4e-3 * c.ch);
  }
};
