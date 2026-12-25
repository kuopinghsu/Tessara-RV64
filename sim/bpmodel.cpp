// Trace-driven model of the branch prediction unit, to compare designs quickly.
//   c++ -O3 -std=c++17 sim/bpmodel.cpp -o build/bpmodel
//   build/bpmodel trace.bt [key=value ...]          traces: Vtb_top --btrace
// It follows the fetch blocks like the hardware: one table lookup for each 16-byte
// block, with the history before the previous block (see rtl/lv_bpu.sv).
#include <algorithm>
#include <array>
#include <cinttypes>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <map>
#include <string>
#include <vector>
using namespace std;
typedef uint64_t u64;
struct Rec { u64 pc, next; uint32_t info, seq; };
static map<string, int> P = {
  {"tage", 0}, {"nt", 4}, {"rows", 9}, {"tag", 9}, {"l0", 6}, {"l1", 14}, {"l2", 32}, {"l3", 64}, {"l4", 128}, {"l5", 200},
  {"base", 11}, {"basehist", -1}, {"newtag", 1}, {"nthist", 1}, {"useralt", 1}, {"delay", 8}, {"btb", 9}, {"ures", 18},
  {"loop", 0}, {"top", 0}, {"ways", 1}, {"allocn", 1}, {"cbits", 3}, {"itt", 0}, {"slot", 1}, {"skip", 0}, {"inj", 2}, {"ind", 0}, {"stale", 1}, {"allocp", 1}, {"skipa", 1}, {"ufail", 0}, {"skipweak", 0}, {"nomiss", 0}, {"rinit", 0}, {"slot3", 0}, {"bslot3", 0}};
struct H {                                   // history, newest bits at the bottom
  u64 w[4] = {};
  void push(unsigned n, u64 x) { for (int i = 3; i > 0; i--) w[i] = n ? w[i] << n | w[i-1] >> (64 - n) : w[i]; w[0] = (w[0] << n) ^ x; }
  u64 fold(int len, int n) const {           // xor of n-bit pieces of the newest len bits
    u64 r = 0; for (int p = 0; p < len; p += n) { int k = min(n, len - p); u64 v = w[p >> 6] >> (p & 63); if ((p & 63) && (p >> 6) < 3) v |= w[(p >> 6) + 1] << (64 - (p & 63)); r ^= v & ((1ull << k) - 1); }
    return r; }
};
struct TE { bool v = false; unsigned tag = 0, slot = 0; int c = 0; int u = 0; };
struct BE { bool v = false; u64 pc = 0, tgt = 0; int ty = 0; };
struct LE { u64 pc = ~0ull; int trip = 0, cur = 0, conf = 0; bool dir = false; };
int main(int argc, char** argv) {
  for (int i = 2; i < argc; i++) { string a = argv[i]; auto e = a.find('='); if (e == string::npos || !P.count(a.substr(0, e))) { fprintf(stderr, "unknown %s\n", argv[i]); return 2; } P[a.substr(0, e)] = atoi(a.c_str() + e + 1); }
  FILE* f = fopen(argv[1], "rb"); if (!f) return 2;
  vector<Rec> t; { fseek(f, 0, SEEK_END); size_t n = ftell(f) / sizeof(Rec); rewind(f); t.resize(n); if (fread(t.data(), sizeof(Rec), n, f) != n) return 2; fclose(f); }
  const int NT = P["nt"], R = P["rows"], TB = P["tag"], B = P["base"], BH = P["basehist"] >= 0 ? P["basehist"] : P["tage"] ? 0 : 16, BI = P["btb"], CM = 1 << (P["cbits"] - 1);
  const bool tage = P["tage"], newtag = P["newtag"]; const int WY = P["ways"], delay = P["delay"], slotb = P["slot"];
  int L[6] = {P["l0"], P["l1"], P["l2"], P["l3"], P["l4"], P["l5"]};
  vector<array<int8_t, 8>> base(1u << B); for (auto& r : base) for (auto& c : r) c = 1;
  vector<vector<TE>> T(NT, vector<TE>((size_t)WY << R));
  if (P["rinit"]) { unsigned x = 12345; auto rn = [&](unsigned m) { x = x * 1103515245u + 12345u; return (x >> 12) % m; }; for (auto& b : T) for (auto& e : b) e = TE{true, rn(1u << TB), rn(P["slot3"] ? 8 : 4), (int)rn(2 * CM) - CM, (int)rn(2)}; for (auto& w : base) for (auto& c : w) c = rn(4); }
  vector<BE> btb(2u << BI); vector<LE> lp(64); vector<u64> itt(1024); int brnd = 0, useralt = 0; unsigned alloc_rr = 0; long tick = 0;
  vector<u64> ras; H h, hprev, hidx; int nb = 0; u64 lastbr = 0; bool lasttk = false;
  u64 cur = 0; bool have = false; u64 blk = ~0ull;
  long nc = 0, mc = 0, mj = 0, rd = 0, mr = 0, nbtbmiss = 0; map<u64, pair<long, long>> per; map<int, long> prov;
  struct LK { unsigned row = 0; unsigned ix[6] = {}, tg[6] = {}; } lk;
  struct Upd { LK k; int slot; int bs; bool tk; int prov, way; int alt; bool ppred, apred, pred, weak; int bc; int pc = 0, pu = 0; unsigned us = 0; };
  deque<Upd> q;
  auto look = [&](u64 b) {                   // table lookup for block b
    lk.row = ((b >> 4) ^ hidx.fold(BH, B)) & ((1u << B) - 1);
    for (int i = 0; i < NT; i++) {
      const H& ht = newtag ? h : hidx;       // the tag check may use the complete history
      lk.ix[i] = ((b >> 4) ^ (b >> (4 + R)) ^ hidx.fold(L[i], R)) & ((1u << R) - 1);
      lk.tg[i] = ((b >> 4) ^ ht.fold(L[i], TB) ^ (ht.fold(L[i], TB - 1) << 1)) & ((1u << TB) - 1);
    }
  };
  auto apply = [&](const Upd& u) {
    auto& bc = base[u.k.row][u.bs];
    if (!tage) { int b = P["stale"] ? u.bc : bc; b = u.tk ? min(3, b + 1) : max(0, b - 1); if (!P["stale"] || b != u.bc) bc = b; return; }
    // As in hardware: everything is computed from the values read at the prediction
    // (stale=1), or from the current ones (stale=0).
    tick++; const bool st = P["stale"];
    auto bupd = [&] { int b = st ? u.bc : bc; bc = u.tk ? min(3, b + 1) : max(0, b - 1); };
    if (u.prov >= 0) {
      TE& e = T[u.prov][u.k.ix[u.prov] * WY + u.way];
      if (st || (e.tag == u.k.tg[u.prov] && (int)e.slot == u.slot)) {
        int c = st ? u.pc : e.c; e.c = u.tk ? min(CM - 1, c + 1) : max(-CM, c - 1);
        if (u.ppred != u.apred) e.u = u.ppred == u.tk;
      }
      if (u.weak && u.ppred != u.apred) useralt = max(-8, min(7, useralt + (u.apred == u.tk ? 1 : -1)));
      if (u.weak && u.alt < 0) bupd();
    } else bupd();
    if ((P["allocp"] ? u.ppred : u.pred) != u.tk && u.prov < NT - 1) {
      int s0 = u.prov + 1, n = 0; if (P["skipa"] && s0 < NT - 1 && (++alloc_rr & 3) == 0) s0++;
      for (int i = s0; i < NT && n < P["allocn"]; i++)
        for (int w = 0; w < WY; w++) { TE& e = T[i][u.k.ix[i] * WY + (w + tick) % WY];
          if (st && WY == 1 ? !(u.us >> i & 1) : (!e.v || !e.u)) { e = TE{true, u.k.tg[i], (unsigned)u.slot, u.tk ? 0 : -1, 0}; n++; break; } }
      if (!n && P["ufail"]) { static int fc = 0; if (++fc >= P["ufail"]) { fc = 0; T[s0][u.k.ix[s0] * WY] = TE{true, u.k.tg[s0], (unsigned)u.slot, u.tk ? 0 : -1, 0}; } }
      else if (!n) for (int i = u.prov + 1; i < NT; i++) for (int w = 0; w < WY; w++) T[i][u.k.ix[i] * WY + w].u = 0;
    }
  };
  for (size_t n = 0; n < t.size(); n++) {
    const Rec& r = t[n]; int ty = r.info & 3; bool ind = r.info & 4, rvc = r.info & 8, cond = (r.info & 7) == 0;
    u64 last = r.pc + (rvc ? 0 : 2), seqpc = r.pc + (rvc ? 2 : 4); bool tk = r.next != seqpc || !cond;
    bool cnt = (long)n >= P["skip"];
    if (!have || r.pc < cur || r.pc - cur > 65536) { cur = r.pc; blk = ~0ull; have = true; }
    // enter the blocks up to the one that holds the last halfword of the branch
    if (blk == ~0ull) { blk = cur & ~15ull; look(blk); }
    while (blk != (last & ~15ull)) { hidx = h; h.push(nb, 0); nb = 0; blk += 16; look(blk); }
    int off = last >> 1 & 7, slot = slotb ? off >> 1 : off; (void)slot;
    unsigned bs = (last >> 4 & ((1u << BI) - 1)) * 2; int bw = -1; for (int w = 0; w < 2; w++) if (btb[bs + w].v && btb[bs + w].pc == last) bw = w;
    bool pred = false, misp = false; Upd u{}; bool lookup = false;
    if (cond) {
      if (cnt) nc++;
      u.k = lk; u.slot = P["slot3"] ? off : off >> 1; u.bs = P["bslot3"] ? off : off >> 1; u.tk = tk; u.prov = u.alt = -1; u.bc = base[lk.row][u.bs];
      bool bp = u.bc >= 2; pred = bp; u.ppred = u.apred = bp;
      if (tage) {
        for (int i = 0; i < NT; i++) u.us |= (unsigned)(T[i][lk.ix[i] * WY].v && T[i][lk.ix[i] * WY].u) << i;
        for (int i = NT - 1; i >= 0 && u.alt < 0; i--) for (int w = 0; w < WY; w++) { TE& e = T[i][lk.ix[i] * WY + w]; if (e.v && e.tag == lk.tg[i] && (int)e.slot == u.slot) {
          if (u.prov < 0) { u.pc = e.c; u.pu = e.u; u.prov = i; u.way = w; u.ppred = e.c >= 0; u.weak = !e.u && (e.c == 0 || e.c == -1); } else if (u.alt < 0) { u.alt = i; u.apred = e.c >= 0; } } }
        if (P["skipweak"] && useralt >= 0) {
          pred = bp; for (int i = NT - 1; i >= 0; i--) { TE& e = T[i][lk.ix[i] * WY]; if (e.v && e.tag == lk.tg[i] && (int)e.slot == u.slot && !(!e.u && (e.c == 0 || e.c == -1))) { pred = e.c >= 0; break; } }
        } else pred = u.prov < 0 ? bp : (u.weak && P["useralt"] && useralt >= 0) ? u.apred : u.ppred;
      }
      if (P["nomiss"] && bw < 0) { u.prov = -1; u.us = tk ? 0 : ~0u; pred = false; u.ppred = u.apred = false; }
      u.pred = pred; lookup = true;
      if (P["loop"]) { LE& e = lp[(last >> 1) & 63]; if (e.pc == last && e.conf >= 3) pred = (e.cur + 1 >= e.trip) ? !e.dir : e.dir;
        if (e.pc != last) { if (tk != pred) e = LE{last, 0, 0, 0, true}; }
        else if (tk == e.dir) { if (++e.cur > 1023) e.pc = ~0ull; }
        else { if (e.cur + 1 == e.trip) { if (e.conf < 3) e.conf++; } else { e.trip = e.cur + 1; e.conf = 0; } e.cur = 0; } }
      bool fp = pred && bw >= 0; if (bw < 0 && tk && cnt) nbtbmiss++;
      misp = fp != tk; if (cnt) { mc += misp; if (P["top"]) { auto& p = per[r.pc]; p.first++; p.second += misp; } prov[u.prov] += 1; }
      if (delay == 0) apply(u); else { q.push_back(u); while ((int)q.size() > delay || (misp && !q.empty())) { apply(q.front()); q.pop_front(); } }
      if (misp && tk && bw < 0) { int w = brnd ^= 1; btb[bs + w] = BE{true, last, r.next, 0}; }
    } else if (ind && ty == 3) { u64 x = ras.empty() ? 0 : ras.back(); if (!ras.empty()) ras.pop_back(); if (bw < 0) { if (cnt) rd++; int w = brnd ^= 1; btb[bs + w] = BE{true, last, r.next, 3}; } if (x != r.next && cnt) mr++; }
    else if (ind) {
      u64 x = bw >= 0 ? btb[bs + bw].tgt : 0; unsigned ii = ((last >> 1) ^ hidx.fold(P["ind"], 10)) & 1023;
      if (P["itt"] && itt[ii]) x = itt[ii];
      if (x != r.next) { if (cnt) { mj++; if (P["top"]) { per[r.pc].second++; } } int w = bw >= 0 ? bw : (brnd ^= 1); btb[bs + w] = BE{true, last, r.next, ty}; } itt[ii] = r.next; if (cnt && P["top"]) per[r.pc].first++; }
    else if (bw < 0) { if (cnt) rd++; int w = brnd ^= 1; btb[bs + w] = BE{true, last, r.next, ty}; }
    if (ty == 2) { ras.push_back(seqpc); if (ras.size() > 16) ras.erase(ras.begin()); }
    (void)lookup; (void)lastbr; (void)lasttk; (void)hprev;
    if (tk) {
      hidx = h; unsigned mix = ((last >> 1) ^ (r.next >> 2)) & 63; h.push(nb + P["inj"], mix); nb = 0;
      cur = r.next; blk = cur & ~15ull; look(blk);
    } else {
      if (P["nthist"] && bw >= 0 && nb < 3) nb++;
      cur = seqpc; if ((cur & ~15ull) != blk) { hidx = h; h.push(nb, 0); nb = 0; blk = cur & ~15ull; look(blk); }
    }
  }
  double k = t.size() ? (t.back().seq - t[min((size_t)P["skip"], t.size() - 1)].seq) / 1000.0 : 1;
  string nm = argv[1]; nm = nm.substr(nm.rfind('/') + 1);
  printf("%-18s cond %8ld misp %7ld (btb miss %ld) ind %6ld ret %5ld  total %7ld = %6.2f/kinst  redirects %.2f/kinst\n", nm.c_str(), nc, mc, nbtbmiss, mj, mr, mc + mj + mr, (mc + mj + mr) / k, rd / k);
  if (P["top"]) { vector<pair<long, u64>> v; for (auto& p : per) v.push_back({p.second.second, p.first}); sort(v.rbegin(), v.rend()); for (int i = 0; i < P["top"] && i < (int)v.size(); i++) printf("   %016" PRIx64 "  %7ld of %7ld\n", v[i].second, v[i].first, per[v[i].second].first); }
}
