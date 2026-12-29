// Trace-driven model of the branch prediction unit (rtl/lv_bpu.sv), to compare designs quickly.
//   c++ -O3 -std=c++17 sim/bpmodel.cpp -o build/bpmodel
//   build/bpmodel trace.bt[,trace.bt...] [key=value ...]          traces: Vtb_top --btrace
// Without options it is the predictor of the core with 4 issues.  It goes through a trace fetch by fetch as the hardware does: a
// fetch ends with the first taken branch or after one or two blocks of 16 bytes, and reads one row of every table for each block.
// The row depends on the history at the entry of the fetch before, the tag on the complete history.  A branch trains the tables with
// what it read at its prediction, some fetches later, or with one of the last writes if that has changed the counter since.  Left out: fetches on a wrong path, table writes that find no free
// cycle, and the next-block table, which costs cycles and no mispredictions.
// Several traces run one after the other in the same tables, each at other addresses, as programs that take turns.
#include <algorithm>
#include <cinttypes>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <map>
#include <string>
#include <vector>
using namespace std;
typedef uint64_t u64;
struct Rec { u64 pc, next; uint32_t info, seq; };   // of one branch or jump: address, address of the next instruction, kind (see tb.cpp), number
static map<string, int> P = {
  {"w", 4},                                         // issues, 1, 2 or 4: sizes as in lv_pkg.sv unless they are given
  {"nt", 0}, {"ghr", 0},                            // tagged tables, 4 to 8 (LV_TG_N), and bits of history (LV_GHR_W);  0: as in lv_pkg.sv
  {"l0", 0}, {"l1", 0}, {"l2", 0}, {"l3", 0}, {"l4", 0}, {"l5", 0}, {"l6", 0}, {"l7", 0},     // bits of history of each table;  0: as tg_len in lv_pkg.sv
  {"rows", 9}, {"tag", 0}, {"base", 11}, {"btb", 9},     // 2^n rows of the tagged tables, the 2-bit counters and the BTB (of each bank);  bits of a tag
  {"age", 4}, {"period", 256}, {"allocn", 0}, {"skip1", 0},   // LV_TG_AGE, length of a period, entries for each allocation, leave out the first table every n-th time
  {"late", 1},                                      // LV_BR_LATE
  {"last", 2},                                      // LV_TRN_LAST
  {"wait", 0}, {"waiti", 0},                        // a branch trains after so many fetches and instructions;  0: about as many as in the core
  {"rinit", 0},                                     // not 0: random contents at the start
  {"top", 0}, {"skip", 0}, {"max", 0}, {"stat", 0}, // the n branches with most mispredictions;  first records that are not counted;  records;  more numbers
};
struct Hist {                                       // global history, the newest bits at the bottom
  u64 w[4] = {};
  void push(unsigned mix) { for (int i = 3; i > 0; i--) w[i] = w[i] << 2 | w[i-1] >> 62; w[0] = w[0] << 2 ^ mix; }
  bool bit(int i) const { return w[i >> 6] >> (i & 63) & 1; }
};
struct Fold {                                       // exclusive-or of the n-bit pieces of the newest len bits
  int len = 0, n = 1; unsigned v = 0;
  void push(const Hist& h, unsigned mix) {          // h: before the shift
    v = (v << 2 | v >> (n - 2)) & ((1u << n) - 1);
    for (int i = len - 2; i < len; i++) v ^= (unsigned)h.bit(i) << (i + 2) % n;
    for (; mix; mix >>= n) v ^= mix & ((1u << n) - 1);
  }
};
struct TagE { uint16_t tag = 0; uint8_t slot = 0, u = 0; int8_t c = -4; };       // c >= 0: taken
struct BtbE { bool v = false; uint8_t off = 0, ty = 0; unsigned tag = 0; u64 tgt = 0; };
static const int MT = 8;

int main(int argc, char** argv) {
  if (argc < 2) { fprintf(stderr, "bpmodel trace.bt[,trace.bt...] [key=value ...]\nkeys:"); for (auto& p : P) fprintf(stderr, " %s=%d", p.first.c_str(), p.second); fprintf(stderr, "\n"); return 2; }
  for (int i = 2; i < argc; i++) {
    string a = argv[i]; auto e = a.find('=');
    if (e == string::npos || !P.count(a.substr(0, e))) { fprintf(stderr, "unknown %s\n", argv[i]); return 2; }
    P[a.substr(0, e)] = atoi(a.c_str() + e + 1);
  }
  const int W = P["w"], FSB = W == 4 ? 2 : 1, FSW = FSB - 1, NT = P["nt"] ? P["nt"] : W == 4 ? 6 : 4, GHR = P["ghr"] ? P["ghr"] : W == 4 ? 128 : 64;
  const int R = P["rows"], B = P["base"], BI = P["btb"], TW = P["tag"] ? P["tag"] : P["age"] ? 8 : 9, PERIOD = P["period"];
  const int AGE = P["age"]; const bool LATE = P["late"];
  const int ALLOCN = P["allocn"] ? P["allocn"] : AGE ? 2 : 1, SKIP1 = P["skip1"] ? P["skip1"] : AGE ? 2 : 4,
    WAIT = P["wait"] ? P["wait"] : 8 * W, WAITI = P["waiti"] ? P["waiti"] : W == 1 ? 40 : W == 2 ? 96 : 128, LAST = P["last"];
  if (NT < 1 || NT > MT || GHR > 256) { fprintf(stderr, "at most %d tables and 256 bits of history\n", MT); return 2; }
  static const int S4[] = {8, 18, 36}, L4[] = {8, 20, 48}, S5[] = {6, 12, 22, 38}, L5[] = {8, 16, 30, 60}, S6[] = {6, 10, 16, 26, 42}, L6[] = {8, 14, 26, 46, 80}, L8[] = {6, 10, 16, 26, 42, 66, 106};
  int L[MT]; const int* LT = NT <= 4 ? GHR > 96 ? L4 : S4 : NT == 5 ? GHR > 96 ? L5 : S5 : NT == 6 ? GHR > 96 ? L6 : S6 : L8;
  for (int i = 0; i < NT; i++) { int l = P["l" + to_string(i)]; L[i] = min(l ? l : i == NT - 1 ? GHR : LT[i], 256); }

  // ---- tables
  vector<vector<TagE>> T(NT, vector<TagE>((size_t)FSB << R));
  vector<uint8_t> base((size_t)FSB << (B + 2), 0);
  vector<BtbE> btb((size_t)FSB << (BI + 1));
  if (P["rinit"]) {
    u64 x = 88172645463325252ull + P["rinit"] * 0x9E3779B97F4A7C15ull; auto rn = [&](unsigned m) { x ^= x << 13; x ^= x >> 7; x ^= x << 17; return (unsigned)((x >> 20) % m); };
    for (auto& t : T) for (auto& e : t) { e.tag = rn(1u << TW); e.slot = rn(8); e.c = (int)rn(8) - 4; e.u = rn(AGE ? 4 : 2); }
    for (auto& c : base) c = rn(4);
  }
  Hist h; Fold fx[MT], f1[MT], f2[MT]; unsigned px[MT] = {};     // hashes of the history for the rows and tags; px: for the rows of this fetch
  for (int i = 0; i < NT; i++) { fx[i].len = f1[i].len = f2[i].len = L[i]; fx[i].n = R; f1[i].n = TW; f2[i].n = TW - 1; }
  auto taken = [&](u64 last, u64 tgt) {
    unsigned m = (last >> 1 ^ tgt >> 2) & 63;
    for (int i = 0; i < NT; i++) { fx[i].push(h, m); f1[i].push(h, m); f2[i].push(h, m); }
    h.push(m);
  };
  // ---- training
  struct Upd { long when; unsigned seq; bool tk; int slot, bi, bc, prov, alt; unsigned ix[MT], tg[MT]; int8_t c[MT]; bool u[MT]; };
  deque<Upd> q;
  int ep = 1, tick = 0, ua = 0, skipc = 0, failc = 0;            // running period; failures more than successes; new entries count if ua < 0
  long s_alloc = 0, s_fail = 0, s_periods = 0;
  auto weak = [](int c) { return c == 0 || c == -1; };
  struct Last { int t; unsigned ix, tg; int slot; int8_t c; }; deque<Last> lt, lb;                 // the last writes of the tagged tables and of the 2-bit counters
  auto note = [&](deque<Last>& d, Last l) { d.push_front(l); if ((int)d.size() > LAST) d.pop_back(); };
  auto train = [&](Upd u) {
    if (u.prov >= 0) for (auto& l : lt) if (l.t == u.prov && l.ix == u.ix[l.t] && l.tg == u.tg[l.t] && l.slot == u.slot) { u.c[l.t] = l.c; break; }
    for (auto& l : lb) if ((int)l.ix == u.bi) { u.bc = l.c; break; }
    const int p = u.prov; const bool bp = u.bc >= 2, pp = p >= 0 ? u.c[p] >= 0 : bp, ap = u.alt >= 0 ? u.c[u.alt] >= 0 : bp, wk = p >= 0 && !u.u[p] && weak(u.c[p]);
    if (p < 0 || (wk && u.alt < 0)) { const int c = u.tk ? min(3, u.bc + 1) : max(0, u.bc - 1); if (c != u.bc) { base[u.bi] = c; note(lb, {0, (unsigned)u.bi, 0, 0, (int8_t)c}); } }
    if (p >= 0) {
      const int c = u.tk ? min(3, u.c[p] + 1) : max(-4, u.c[p] - 1); const bool us = pp != ap ? pp == u.tk : u.u[p];
      if (c != u.c[p]) note(lt, {p, u.ix[p], u.tg[p], u.slot, (int8_t)c});
      if (c != u.c[p] || us != u.u[p]) T[p][u.ix[p]] = TagE{(uint16_t)u.tg[p], (uint8_t)u.slot, (uint8_t)(us ? ep : 0), (int8_t)c};
      if (wk && pp != ap) ua = max(-8, min(7, ua + (ap == u.tk ? 1 : -1)));
    }
    if (pp == u.tk || p == NT - 1) return;
    const int first = p + 1; int n = 0; const bool sk = skipc == 0; skipc = (skipc + 1) % SKIP1; s_alloc++;
    auto put = [&](int i) { T[i][u.ix[i]] = TagE{(uint16_t)u.tg[i], (uint8_t)u.slot, 0, (int8_t)(u.tk ? 0 : -1)}; };
    for (int i = first; i < NT && n < ALLOCN; i++) if (!u.u[i] && !(i == first && sk && i < NT - 1)) { put(i); n++; i++; }      // a second one is not in the next table
    if (!n) { s_fail++; if (!AGE) { if (failc == 3) put(first); failc = (failc + 1) & 3; } }
    if (AGE) {
      int full = 0; while (first + full < NT && u.u[first + full]) full++;
      tick = max(0, tick + (first + full < NT ? full - 2 : full * AGE));
      if (tick >= PERIOD) { tick = 0; ep = ep % 3 + 1; s_periods++; }
    }
  };
  // ---- BTB: the way of a new branch as in lv_bpu.sv
  long now = 0; struct Bw { long when; size_t ix; BtbE e; }; deque<Bw> bq;
  unsigned lfsr = 1; size_t lwrow = 0; int lwoff = 0, lwway = 0;
  auto learn = [&](u64 last, u64 tgt, int ty, int way) {         // way < 0: it has none
    const size_t row = last >> 4 & ((FSB << BI) - 1); const int off = last >> 1 & 7;
    if (way < 0) { way = row != lwrow ? (int)(lfsr & 1) : lwway ^ ((off != lwoff) & ((lfsr >> 2 & 1) | (lfsr >> 5 & 1))); lfsr = (lfsr << 1 & 127) | ((lfsr >> 6 ^ lfsr >> 5) & 1); }
    lwrow = row; lwoff = off; lwway = way; bq.push_back({now + 2, row * 2 + way, BtbE{true, (uint8_t)off, (uint8_t)ty, (unsigned)(last >> (4 + FSW + BI) & 0x3fff), tgt}});
  };

  // ---- the traces
  vector<string> files; { string a = argv[1]; size_t p = 0; while (p <= a.size()) { size_t e = min(a.find(',', p), a.size()); files.push_back(a.substr(p, e - p)); p = e + 1; } }
  u64 ras[16] = {}; int rp = 0; double sk = 0; long sm = 0, sl = 0;
  for (size_t fn = 0; fn < files.size(); fn++) {
    FILE* f = fopen(files[fn].c_str(), "rb"); if (!f) { perror(files[fn].c_str()); return 2; }
    vector<Rec> t; { fseek(f, 0, SEEK_END); size_t n = ftell(f) / sizeof(Rec); rewind(f); if (P["max"]) n = min(n, (size_t)P["max"]); t.resize(n); if (!n || fread(t.data(), sizeof(Rec), n, f) != n) { fprintf(stderr, "%s: no records\n", files[fn].c_str()); return 2; } fclose(f); }
    if (files.size() > 1) for (auto& r : t) { r.pc += (u64)fn << 20; r.next += (u64)fn << 20; }
    while (!q.empty()) { train(q.front()); q.pop_front(); }
    long nc = 0, mc = 0, mind = 0, mret = 0, late = 0, lateok = 0, nobtb = 0, rtl = 0, prov[MT + 1] = {}, pmis[MT + 1] = {}; s_alloc = s_fail = s_periods = 0;
    struct Br { long n = 0, m = 0, tk = 0, r = 0; }; map<u64, Br> per;
    u64 cur = t[0].pc; size_t n = 0;
    while (n < t.size()) {
      { u64 last = t[n].pc + (t[n].info & 8 ? 0 : 2); if (last < cur || last - cur > 65536) cur = t[n].pc; }       // a trap came between
      // ------------------------------------------------------------ one fetch
      now++;
      while (!q.empty() && q.front().when <= now && q.front().seq + WAITI <= t[n].seq) { train(q.front()); q.pop_front(); }
      while (!bq.empty() && bq.front().when < now) { btb[bq.front().ix] = bq.front().e; bq.pop_front(); }
      const u64 end = (cur & ~15ull) + (FSB == 2 && (cur >> 4 & 3) != 3 ? 32 : 16);
      unsigned ex[MT]; for (int i = 0; i < NT; i++) ex[i] = fx[i].v;       // for the rows of the next fetch
      struct { bool v = false; unsigned ix[MT], tg[MT]; TagE e[MT]; uint8_t c[4]; } rd[2];                          // what the banks deliver
      for (;;) {
        if (n >= t.size()) break;
        const Rec& r = t[n]; const int ty = r.info & 3; const bool ind = r.info & 4, rvc = r.info & 8, cond = (r.info & 7) == 0, cnt = n >= (size_t)P["skip"];
        const u64 last = r.pc + (rvc ? 0 : 2), seq = r.pc + (rvc ? 2 : 4);     // last halfword, the next instruction
        if (last < cur || last >= end) { copy(ex, ex + NT, px); cur = end; break; }
        n++;
        const int bk = FSB == 2 ? last >> 4 & 1 : 0, off = last >> 1 & 7; const bool tk = !cond || r.next != seq;
        const size_t bix = (last >> 4 & ((FSB << BI) - 1)) * 2; int way = -1;
        for (int w = 0; w < 2; w++) { const BtbE& e = btb[bix + w]; if (e.v && e.tag == (last >> (4 + FSW + BI) & 0x3fff) && e.off == off) way = w; }
        bool misp = false;
        if (cond) {
          auto& k = rd[bk];
          if (!k.v) {
            const u64 b = last >> 4; k.v = true;
            for (int i = 0; i < NT; i++) { k.ix[i] = (((b >> FSW) ^ (b >> (FSW + R)) ^ px[i]) & ((1u << R) - 1)) << FSW | bk; k.tg[i] = (b ^ f1[i].v ^ f2[i].v << 1) & ((1u << TW) - 1); k.e[i] = T[i][k.ix[i]]; }
            for (int i = 0; i < 4; i++) k.c[i] = base[((b >> FSW & ((1u << B) - 1)) << FSW | bk) * 4 + i];
          }
          Upd u; u.when = now + WAIT; u.seq = r.seq; u.tk = tk; u.slot = off; u.prov = u.alt = -1; u.bc = k.c[off >> 1]; u.bi = ((last >> (4 + FSW) & ((1u << B) - 1)) << FSW | bk) * 4 + (off >> 1);
          int pv = -1; bool dir = u.bc >= 2;
          for (int i = 0; i < NT; i++) {
            u.ix[i] = k.ix[i]; u.tg[i] = k.tg[i]; u.c[i] = k.e[i].c; u.u[i] = k.e[i].u == ep;
            if (k.e[i].tag != k.tg[i] || k.e[i].slot != off) continue;
            u.alt = u.prov; u.prov = i;
            if (u.u[i] || ua < 0 || !weak(u.c[i])) { pv = i; dir = u.c[i] >= 0; }       // the last one with the longest history counts
          }
          const bool lt = way < 0 && dir && LATE;       // followed from the decode stage on
          misp = (dir && (way >= 0 || LATE)) != tk;
          if (cnt) { nc++; mc += misp; nobtb += misp && way < 0; late += lt; lateok += lt && tk; prov[pv + 1]++; pmis[pv + 1] += misp; }
          q.push_back(u);
          if (lt || (misp && tk)) learn(last, r.next, 0, way);
        } else if (ind) {
          misp = ty == 3 ? ras[rp] != r.next : way < 0 || btb[bix + way].tgt != r.next;
          if (cnt) { (ty == 3 ? mret : mind) += misp; late += ty == 3 && way < 0; lateok += ty == 3 && way < 0; }
          if (misp || way < 0) learn(last, r.next, ty, way);
        } else if (way < 0) { if (cnt) { late++; lateok++; } learn(last, r.next, ty, way); }
        if (cnt) { rtl += r.info >> 4 & 1; if (P["top"]) { auto& p = per[r.pc]; p.n++; p.m += misp; p.tk += tk; p.r += r.info >> 4 & 1; } }
        if (ty == 2) { rp = (rp + 1) & 15; ras[rp] = seq; } else if (ty == 3 && ind) rp = (rp - 1) & 15;
        if (misp) {                                  // the older branches are resolved, and this one trains soon
          while (q.size() > (size_t)cond) { train(q.front()); q.pop_front(); }
          if (cond) { q.front().when = now + 4; q.front().seq = 0; }
        }
        if (tk) { copy(ex, ex + NT, px); taken(last, r.next); cur = r.next; break; }
        if (misp) { cur = seq; if (off == 7) copy(ex, ex + NT, px); break; }       // the fetch goes on behind it, in the same rows if it is the same block
      }
    }
    // ---- results
    const double k = max(0.001, (t.back().seq - t[min((size_t)P["skip"], t.size() - 1)].seq) / 1000.0); const long m = mc + mind + mret; sk += k; sm += m; sl += late;
    string nm = files[fn]; nm = nm.substr(nm.rfind('/') + 1);
    printf("%-22s cond %8ld misp %7ld (not in the BTB %6ld) ind %6ld ret %5ld  total %7ld = %6.3f/kinst  late %6.3f/kinst", nm.c_str(), nc, mc, nobtb, mind, mret, m, m / k, late / k);
    if (t[0].info & 32) printf("  RTL %7ld = %6.3f/kinst", rtl, rtl / k);       // what the core that made the trace predicted wrong
    printf("\n");
    if (P["stat"]) { printf("   late redirects %ld, right %ld; allocations %ld, without room %ld, periods %ld; mispredictions/branches of counters and tables:", late, lateok, s_alloc, s_fail, s_periods); for (int i = 0; i <= NT; i++) printf(" %ld/%ld", pmis[i], prov[i]); printf("\n"); }
    vector<pair<long, u64>> v; for (auto& p : per) v.push_back({max(p.second.m, p.second.r), p.first});
    sort(v.rbegin(), v.rend());
    for (int i = 0; i < min(P["top"], (int)v.size()); i++) { const Br& p = per[v[i].second]; printf("   %012" PRIx64 "  %7ld of %8ld wrong, taken %5.1f %%  RTL %7ld\n", v[i].second, p.m, p.n, 100.0 * p.tk / p.n, p.r); }
  }
  if (files.size() > 1) printf("%-22s total %7ld = %6.3f/kinst  late %6.3f/kinst\n", "all", sm, sm / sk, sl / sk);
}
