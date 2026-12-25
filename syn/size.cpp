// Timing-driven gate sizing of a flat mapped netlist.
//
// usage: size design.txt sized.txt [seconds] [wire fF per fanout] [target ns] [seed] [endpoints (regex)]
//
// Without a target (0) the tool looks for the shortest period.  With one it works on all paths that miss
// it, not only on the worst: what is left in the report then needs a change of the RTL.
//
// design.txt comes from 'sta.py --export', sized.txt goes to 'sta.py --sized'.  The logic is never
// changed: cells are exchanged for other drive strengths of the same function, and buffers separate
// uncritical loads from critical nets.  The timing model is the one of sta.py (NLDM tables, rise and
// fall, slews, fixed wire capacitance per fanout).
//
// Every round computes arrival and required times, then tries all drive strengths for each cell near
// the worst slack.  A trial counts the slower driver of the inputs, the effect on the other loads of
// those nets and the slew at the output.  The best netlist seen is kept.
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <regex>
#include <string>
#include <vector>
using namespace std;

struct Table {
  vector<float> x, y, v;                                      // input slew, load, values
  float operator()(float p, float q) const {
    int nx = x.size(), ny = y.size(), i = 0, j = 0;
    while (i < nx - 2 && p >= x[i + 1]) i++;
    while (j < ny - 2 && q >= y[j + 1]) j++;
    float u = (p - x[i]) / (x[i + 1] - x[i]), w = (q - y[j]) / (y[j + 1] - y[j]);
    const float *a = &v[i * ny + j], *b = a + ny;
    return (a[0] * (1 - w) + a[1] * w) * (1 - u) + (b[0] * (1 - w) + b[1] * w) * u;
  }
};
struct Arc { int in, sense; Table t[4]; };                    // rise delay, fall delay, rise slew, fall slew
struct Type {
  string name, fam; int drive; float area; int ff, ni, no;
  vector<string> pin; vector<float> cap, setup;               // setup < 0: not a data pin
  vector<vector<Arc>> arcs; vector<int> alt;                  // alt: all drive strengths of this function
};
struct Cell { int t, in[8], out[2]; };
struct Net {
  float load, at[2], slew[2], req[2];                         // [0] rise, [1] fall
  int drv, drvpin; bool pi; float t0;                         // t0: arrival time of an input port
  float osetup;                                               // >= 0: timed output port, -1: other output, -3: none
};
struct Design { vector<Cell> cell; vector<Net> net; vector<vector<pair<int, int>>> sink; vector<string> name; vector<char> timed; };

static vector<Type> T; static Design D; static vector<int> order;
static float wire = 3; static double period, goal, missed;     // goal: the period that required times refer to; missed: sum over endpoints
static const float INF = 1e9, CKSLEW = 0.04f, SLEWCOST = 0.35f;

static void set_loads() {
  for (auto &n : D.net) n.load = n.osetup > -2 ? 5.0f : 0.0f;
  for (auto &c : D.cell) for (int i = 0; i < T[c.t].ni; i++) if (c.in[i] >= 0) D.net[c.in[i]].load += T[c.t].cap[i] + wire;
}
static void set_order() {
  vector<int> wait(D.cell.size(), 0); order.clear(); size_t comb = 0;
  for (size_t k = 0; k < D.cell.size(); k++) {
    Cell &c = D.cell[k]; if (T[c.t].ff) continue;
    comb++;
    for (int i = 0; i < T[c.t].ni; i++) if (c.in[i] >= 0) { int d = D.net[c.in[i]].drv; if (d >= 0 && !T[D.cell[d].t].ff) wait[k]++; }
    if (!wait[k]) order.push_back(k);
  }
  for (size_t h = 0; h < order.size(); h++) {
    Cell c = D.cell[order[h]];
    for (int o = 0; o < T[c.t].no; o++) if (c.out[o] >= 0)
      for (auto &s : D.sink[c.out[o]]) if (!T[D.cell[s.first].t].ff && --wait[s.first] == 0) order.push_back(s.first);
  }
  if (order.size() != comb) { fprintf(stderr, "size: %zu cells are in combinational loops\n", comb - order.size()); exit(1); }
}
struct In { float at[8][2], slew[8][2]; };
static inline bool applies(const Arc &a, int oe, int ie) { return a.sense == 2 || (a.sense == 0) == (ie == oe); }
static inline void inputs(const Cell &c, int ni, In &x) {
  for (int i = 0; i < ni; i++) if (c.in[i] >= 0) for (int e = 0; e < 2; e++) { x.at[i][e] = D.net[c.in[i]].at[e]; x.slew[i][e] = D.net[c.in[i]].slew[e]; }
}
static inline void output(const Type &t, const Cell &c, int o, float load, const In &x, float *at, float *slew) {
  at[0] = at[1] = -1; slew[0] = slew[1] = 0.01f;
  for (auto &a : t.arcs[o]) {
    if (t.ff) { for (int e = 0; e < 2; e++) { at[e] = a.t[e](CKSLEW, load); slew[e] = a.t[2 + e](CKSLEW, load); } continue; }
    if (c.in[a.in] < 0) continue;
    for (int e = 0; e < 2; e++) for (int ie = 0; ie < 2; ie++) if (applies(a, e, ie)) {
      float d = x.at[a.in][ie] + a.t[e](x.slew[a.in][ie], load);
      if (d > at[e]) { at[e] = d; slew[e] = a.t[2 + e](x.slew[a.in][ie], load); }
    }
  }
  if (at[0] < 0) at[0] = at[1] = 0;
  for (int e = 0; e < 2; e++) slew[e] = max(slew[e], 0.001f);
}
static void eval(int k) {
  Cell &c = D.cell[k]; Type &t = T[c.t]; In x; inputs(c, t.ni, x);
  for (int o = 0; o < t.no; o++) if (c.out[o] >= 0) { Net &n = D.net[c.out[o]]; output(t, c, o, n.load, x, n.at, n.slew); }
}
template <class F> static void endpoints(F f) {                // f(net, setup)
  for (auto &c : D.cell) if (T[c.t].ff) for (int i = 0; i < T[c.t].ni; i++) if (T[c.t].setup[i] >= 0 && c.in[i] >= 0 && D.timed[c.in[i]]) f(c.in[i], T[c.t].setup[i]);
  for (size_t n = 0; n < D.net.size(); n++) if (D.net[n].osetup >= 0 && D.timed[n]) f((int)n, D.net[n].osetup);
}
static double arrival() {
  for (auto &n : D.net) { n.at[0] = n.at[1] = n.pi ? n.t0 : 0; n.slew[0] = n.slew[1] = CKSLEW; }
  for (size_t k = 0; k < D.cell.size(); k++) if (T[D.cell[k].t].ff) eval(k);
  for (int k : order) eval(k);
  double w = 0; missed = 0;
  endpoints([&](int n, float su) { double p = max(D.net[n].at[0], D.net[n].at[1]) + su; w = max(w, p); missed += max(0.0, p - goal); });
  return w;
}
static inline void required_at(const Cell &c, int i, float *r) {   // required times at input i of a combinational cell
  const Type &t = T[c.t]; const Net &n = D.net[c.in[i]]; r[0] = r[1] = INF;
  for (int o = 0; o < t.no; o++) if (c.out[o] >= 0) { const Net &x = D.net[c.out[o]];
    for (auto &a : t.arcs[o]) if (a.in == i) for (int e = 0; e < 2; e++) for (int ie = 0; ie < 2; ie++) if (applies(a, e, ie))
      r[ie] = min(r[ie], x.req[e] - a.t[e](n.slew[ie], x.load)); }
}
static void required(float p) {
  for (auto &n : D.net) n.req[0] = n.req[1] = INF;
  endpoints([&](int n, float su) { for (float &r : D.net[n].req) r = min(r, p - su); });
  for (size_t h = order.size(); h-- > 0;) { Cell &c = D.cell[order[h]];
    for (int i = 0; i < T[c.t].ni; i++) if (c.in[i] >= 0) { float r[2]; required_at(c, i, r); for (int e = 0; e < 2; e++) D.net[c.in[i]].req[e] = min(D.net[c.in[i]].req[e], r[e]); } }
}
static inline float slack(int n) { return min(D.net[n].req[0] - D.net[n].at[0], D.net[n].req[1] - D.net[n].at[1]); }
static double area() { double a = 0; for (auto &c : D.cell) a += T[c.t].area; return a; }

// required time of net n for all its loads except cell k
static void required_others(int n, int k, float *r) {
  r[0] = r[1] = D.net[n].osetup >= 0 && D.timed[n] ? goal - D.net[n].osetup : INF;
  for (auto &s : D.sink[n]) if (s.first != k) { const Cell &c = D.cell[s.first]; const Type &t = T[c.t]; float q[2];
    if (t.ff) q[0] = q[1] = t.setup[s.second] >= 0 && D.timed[n] ? goal - t.setup[s.second] : INF; else required_at(c, s.second, q);
    r[0] = min(r[0], q[0]); r[1] = min(r[1], q[1]); }
}
// how late the surroundings of cell k are if it has type ty (smaller is better)
static float lateness(int k, int ty) {
  const Cell &c = D.cell[k]; const Type &old = T[c.t], &t = T[ty]; In x; inputs(c, t.ni, x); float m = -INF;
  if (!t.ff) for (int i = 0; i < t.ni; i++) {
    int n = c.in[i]; float dc = t.cap[i] - old.cap[i]; if (n < 0 || dc == 0 || D.net[n].drv < 0) continue;
    const Net &q = D.net[n]; const Cell &g = D.cell[q.drv]; In y; float at[2], sl[2], r[2]; inputs(g, T[g.t].ni, y); output(T[g.t], g, q.drvpin, q.load + dc, y, at, sl);
    bool others = D.sink[n].size() > 1 && D.sink[n].size() < 200; if (others) required_others(n, k, r);
    for (int e = 0; e < 2; e++) { float da = at[e] - q.at[e], ds = sl[e] - q.slew[e]; x.at[i][e] += da; x.slew[i][e] += ds; if (others) m = max(m, q.at[e] + da + SLEWCOST * ds - r[e]); }
  }
  for (int o = 0; o < t.no; o++) if (c.out[o] >= 0) { const Net &n = D.net[c.out[o]]; float at[2], sl[2]; output(t, c, o, n.load, x, at, sl);
    for (int e = 0; e < 2; e++) m = max(m, at[e] + SLEWCOST * (sl[e] - n.slew[e]) - n.req[e]); }
  return m;
}
static int size_cells(float window) {
  vector<pair<float, int>> cand; vector<char> lock(D.cell.size(), 0); int moves = 0;
  for (size_t k = 0; k < D.cell.size(); k++) { float s = INF; const Cell &c = D.cell[k];
    for (int o = 0; o < T[c.t].no; o++) if (c.out[o] >= 0) s = min(s, slack(c.out[o]));
    if (s < window && T[c.t].alt.size() > 1) cand.push_back({s + 0.02f * (rand() / (float)RAND_MAX), (int)k}); }
  sort(cand.begin(), cand.end());
  for (auto &p : cand) { int k = p.second; if (lock[k]) continue;        // a neighbour has changed in this round
    Cell &c = D.cell[k]; const Type &t = T[c.t]; int to = -1; float best = lateness(k, c.t) - 0.0008f;
    for (int a : t.alt) if (a != c.t) { float m = lateness(k, a) + max(0.f, T[a].area - t.area) * 2e-5f; if (m < best) { best = m; to = a; } }
    if (to < 0) continue;
    for (int i = 0; i < t.ni; i++) if (c.in[i] >= 0) { Net &n = D.net[c.in[i]]; n.load += T[to].cap[i] - t.cap[i]; if (n.drv >= 0) lock[n.drv] = 1; }
    for (int o = 0; o < t.no; o++) if (c.out[o] >= 0 && D.sink[c.out[o]].size() < 64) for (auto &s : D.sink[c.out[o]]) lock[s.first] = 1;
    c.t = to; moves++; }
  return moves;
}
// puts the uncritical loads of critical nets behind a buffer, or all of them if the gate is too weak
static int isolate_loads(const vector<int> &bufs) {
  int added = 0; size_t n0 = D.net.size();
  for (size_t n = 0; n < n0; n++) {
    if (D.net[n].drv < 0 || D.sink[n].size() < 3 || D.sink[n].size() > 400 || D.net[n].osetup > -2) continue;
    float s = slack(n); if (s > 0.03f * goal || rand() % 3 == 0) continue;
    const Net q = D.net[n]; vector<pair<float, int>> v; float tail = 0;
    for (size_t i = 0; i < D.sink[n].size(); i++) { auto &k = D.sink[n][i]; const Cell &c = D.cell[k.first]; const Type &t = T[c.t]; float r[2];
      if (t.ff) r[0] = r[1] = t.setup[k.second] >= 0 && D.timed[n] ? goal - t.setup[k.second] : INF; else required_at(c, k.second, r);
      v.push_back({min(r[0] - q.at[0], r[1] - q.at[1]), (int)i}); tail += t.cap[k.second] + wire; }
    sort(v.begin(), v.end());
    const Cell g = D.cell[q.drv]; In x; inputs(g, T[g.t].ni, x); size_t cut = 0; int ty = -1; float best = 0.002f;
    for (size_t c = 0; c < v.size(); c++) {
      if (c > 0) { auto &k = D.sink[n][v[c - 1].second]; tail -= T[D.cell[k.first].t].cap[k.second] + wire; if (v[c].first < s + 0.02f) continue; }
      for (int b : bufs) { const Arc &a = T[b].arcs[0][0]; float at[2], sl[2], gain = INF, bd = 0; output(T[g.t], g, q.drvpin, q.load - tail + T[b].cap[0] + wire, x, at, sl);
        for (int e = 0; e < 2; e++) { gain = min(gain, q.at[e] - at[e] + SLEWCOST * (q.slew[e] - sl[e])); bd = max(bd, a.t[e](sl[e], tail) + SLEWCOST * (a.t[2 + e](sl[e], tail) - q.slew[e])); }
        if (c == 0) gain -= bd;                                   // every load sees the buffer
        if (gain > best && (c == 0 || v[c].first - bd - s >= 0)) { best = gain; cut = c; ty = b; } } }
    if (ty < 0) continue;
    int nn = D.net.size(), kb = D.cell.size(); Net x2 = q; x2.pi = false; x2.osetup = -3; x2.drv = kb; x2.drvpin = 0;
    D.net.push_back(x2); D.sink.push_back({}); D.name.push_back(D.name[n]); D.timed.push_back(D.timed[n]);
    Cell bc; bc.t = ty; fill(bc.in, bc.in + 8, -1); bc.in[0] = n; bc.out[0] = nn; bc.out[1] = -1; D.cell.push_back(bc);
    vector<pair<int, int>> keep;
    for (size_t c = 0; c < v.size(); c++) { auto k = D.sink[n][v[c].second]; if (c < cut) keep.push_back(k); else { D.sink[nn].push_back(k); D.cell[k.first].in[k.second] = nn; } }
    keep.push_back({kb, 0}); D.sink[n] = keep; added++;
  }
  return added;
}

static FILE *in;
static int geti() { int v; if (fscanf(in, "%d", &v) != 1) { fprintf(stderr, "size: bad input file\n"); exit(1); } return v; }
static float getf() { float v; if (fscanf(in, "%f", &v) != 1) { fprintf(stderr, "size: bad input file\n"); exit(1); } return v; }
static string gets_() { static char b[65536]; if (fscanf(in, "%65535s", b) != 1) { fprintf(stderr, "size: bad input file\n"); exit(1); } return b; }
static void read_design(const char *f) {
  in = fopen(f, "r"); if (!in) { perror(f); exit(1); }
  T.resize(geti());
  for (auto &t : T) {
    t.name = gets_(); t.fam = gets_(); t.drive = geti(); t.area = getf(); t.ff = geti(); t.ni = geti(); t.no = geti();
    if (t.ni > 8 || t.no > 2) { fprintf(stderr, "size: %s has too many pins\n", t.name.c_str()); exit(1); }
    for (int i = 0; i < t.ni; i++) { t.pin.push_back(gets_()); t.cap.push_back(getf()); t.setup.push_back(getf()); }
    t.arcs.resize(t.no);
    for (auto &o : t.arcs) { gets_(); o.resize(geti());
      for (auto &a : o) { a.in = geti(); a.sense = geti();
        for (auto &b : a.t) { b.x.resize(geti()); b.y.resize(geti()); b.v.resize(b.x.size() * b.y.size()); for (auto *p : {&b.x, &b.y, &b.v}) for (float &z : *p) z = getf(); } } }
  }
  for (auto &t : T) for (size_t j = 0; j < T.size(); j++) if (t.fam == T[j].fam && t.pin == T[j].pin) t.alt.push_back(j);
  D.net.resize(geti()); D.cell.resize(geti()); D.sink.resize(D.net.size()); D.name.resize(D.net.size()); D.timed.assign(D.net.size(), 1);
  for (auto &n : D.net) { n.drv = -1; n.drvpin = 0; n.pi = false; n.t0 = 0; n.osetup = -3; }
  for (size_t k = 0; k < D.cell.size(); k++) { Cell &c = D.cell[k]; c.t = geti(); fill(c.in, c.in + 8, -1); c.out[0] = c.out[1] = -1; Type &t = T[c.t];
    for (int i = 0; i < t.ni; i++) if ((c.in[i] = geti()) >= 0) D.sink[c.in[i]].push_back({(int)k, i});
    for (int o = 0; o < t.no; o++) if ((c.out[o] = geti()) >= 0) { D.net[c.out[o]].drv = k; D.net[c.out[o]].drvpin = o; } }
  for (int i = geti(); i > 0; i--) { Net &n = D.net[geti()]; n.pi = true; n.t0 = getf(); }
  for (int i = geti(); i > 0; i--) { Net &n = D.net[geti()]; n.osetup = getf(); }
  for (auto &x : D.name) x = gets_();
  fclose(in);
}

int main(int ac, char **av) {
  if (ac < 3) { fprintf(stderr, "usage: size design.txt sized.txt [seconds] [wire fF] [target ns] [seed] [endpoints]\n"); return 1; }
  double limit = ac > 3 ? atof(av[3]) : 60; if (ac > 4) wire = atof(av[4]); srand(ac > 6 ? atoi(av[6]) : 1);
  read_design(av[1]);
  double target = ac > 5 ? atof(av[5]) : 0; if (ac > 7) { regex re(av[7]); for (size_t n = 0; n < D.net.size(); n++) D.timed[n] = regex_search(D.name[n], re); }
  vector<int> bufs; for (size_t i = 0; i < T.size(); i++) if (T[i].fam == "BUF" && T[i].drive <= 16) bufs.push_back(i);
  goal = target; set_order(); set_loads(); period = arrival(); double a0 = area();
  printf("before sizing: period %.3f ns, area %.0f um2\n", period, a0); fflush(stdout);
  auto t0 = chrono::steady_clock::now(); auto elapsed = [&] { return chrono::duration<double>(chrono::steady_clock::now() - t0).count(); };
  auto score = [&] { return target > 0 ? missed : period; }; double best = score(); Design keep = D; int stale = 0, round = 0; float window = 0.12f;
  while (elapsed() < limit && stale < 60) {
    round++; goal = target > 0 ? target : period; required(goal); size_cells(target > 0 ? window * 0.3f : window * goal * 0.5f);
    if (round % 3 == 0 && isolate_loads(bufs)) set_order();
    set_loads(); period = arrival();
    if (score() < best - 0.0003) { best = score(); keep = D; stale = 0; } else stale++;
    if (score() > best * 1.03 || stale % 12 == 11) { D = keep; set_order(); set_loads(); period = arrival(); window = 0.02f + 0.16f * (rand() / (float)RAND_MAX); }
  }
  D = keep; set_order(); set_loads(); period = arrival();
  printf("after sizing:  period %.3f ns, area %.0f um2 (%+.1f %%), %d rounds, %.0f s\n", period, area(), (area() / a0 - 1) * 100, round, elapsed());
  FILE *o = fopen(av[2], "w"); if (!o) { perror(av[2]); return 1; }
  for (auto &c : D.cell) { fputs(T[c.t].name.c_str(), o); for (int i = 0; i < T[c.t].ni; i++) fprintf(o, " %d", c.in[i]); for (int i = 0; i < T[c.t].no; i++) fprintf(o, " %d", c.out[i]); fputc('\n', o); }
  fclose(o);
  if (target > 0) printf("target %.3f ns: missed by %.2f ns in total\n", target, missed);
}
