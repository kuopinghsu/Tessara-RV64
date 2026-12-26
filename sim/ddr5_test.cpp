// ============================================================================
// Test of sim/ddr5.h: every command of random traffic is checked against the spacing rules of DDR5.  The rules and their numbers are
// written down once more in ddr5_check.h, as published (Ramulator 2.1, python/ramulator/dram/ddr5.py), and use nothing of the model.
// Then latencies and bandwidths that can be worked out by hand, and models with one wrong value each, which the checker has to find.
// ============================================================================
#include "ddr5_check.h"
static int errs = 0;
#define CHECK(ok, ...) do { if (!(ok)) { errs++; printf("  FAILED: "); printf(__VA_ARGS__); printf("\n"); } } while (0)

int main(int argc, char** argv) {
  uint64_t N = argc > 1 ? strtoull(argv[1], 0, 0) : 150000;
  // ------------------------------------------------------------------------------------------------- the numbers of the model
  for (auto& r : RULES) { Ddr5 d(r.name); int m[13] = {d.CL, d.RCD, d.RP, d.RAS, d.WR, d.RTP, d.RRDS, d.RRDL, d.CCDL, d.CCDLW, d.WTRS, d.WTRL, d.RTW}; for (int i = 0; i < 13; i++) CHECK(m[i] == r.v[i], "%s: value %d is %d instead of %d", r.name, i, m[i], r.v[i]); }
  printf("timing values of %zu speeds: %s\n", sizeof RULES / sizeof *RULES, errs ? "FAILED" : "ok");

  // --------------------------------------------------------------------------------------------------------- random traffic
  const char* conf[] = {"", "clk=2000", "ch=1", "ch=1,ranks=2,clk=1500", "ranks=4,ch=1,clk=3000", "width=16,ch=1", "gb=8,width=16,ch=1,clk=1200", "gb=32", "page=closed,ch=1", "page=closed,ranks=2,clk=2500", "map=row,ch=1", "map=bank,ch=1,clk=1000",
    "hash=0,ch=1", "refresh=off,ch=1", "rq=4,wq=9,whi=8,wlo=2,ch=1", "starve=60,ch=1", "front=0,back=0,idle=0,ch=1", "ch=4,clk=300", "clk=100,ch=1", "starve=0,ch=1,ranks=2", "ch=4,chhash=1,clk=1200"};
  uint64_t cmds = 0, reads = 0; int runs = 0, wrong = 0;
  const int NC = sizeof conf / sizeof *conf, NR = sizeof RULES / sizeof *RULES; std::vector<Result> res(NC * NR);
  parallel(NC * NR, [&](int i) { auto& r = RULES[i / NC]; Ddr5 d(std::string(r.name) + "," + conf[i % NC]); seed = 1 + i * 7919; res[i] = traffic(d, r, N / 3); });
  for (auto& r : RULES) for (auto c : conf) { Result& q = res[runs]; runs++; cmds += q.cmds; reads += q.reads;
    if (q.bad || q.lost) { wrong++; CHECK(false, "%s,%s: %d violations, first: %s%s", r.name, c, q.bad, q.first.c_str(), q.lost ? "; a read was lost, doubled or early" : ""); } }
  printf("random traffic: %d of %d configurations keep all rules (%" PRIu64 " commands, %" PRIu64 " reads answered once)\n", runs - wrong, runs, cmds, reads);

  // -------------------------------------------------------------------------------------------- latencies worked out by hand
  { Ddr5 d("4800B,clk=2400,front=0,back=0,ch=1,hash=0,refresh=off"); uint64_t t = 100, row = 1ull << 17;                             // one core cycle is one tCK
    uint64_t a = one(d, t, 0), b = one(d, t, 512), c = one(d, t, row * 4);
    CHECK(a == 39 + 1 + 40 + 8, "closed bank: %d", (int)a); CHECK(b == 1 + 40 + 8, "row hit: %d", (int)b); CHECK(c == 39 + 39 + 40 + 8, "row conflict: %d", (int)c);
    printf("latency in tCK, DDR5-4800B: closed bank %d (tRCD + 1 + CL + BL/2 = 88), row hit %d (1 + CL + BL/2 = 49), conflict %d (+ tRP - 1 = 126)\n", (int)a, (int)b, (int)c); }
  { Ddr5 d("4800B,refresh=off"); uint64_t t = 100, a = one(d, t, 0); CHECK(a >= 37 && a <= 38, "600 MHz: %d cycles", (int)a);
    printf("latency at 600 MHz: %d cycles; by hand 10 ns + 36.3 ns + 15 ns = 61.3 ns = 36.8 cycles\n", (int)a); }

  // --------------------------------------------------------------------------------------------------------------- bandwidths
  double peak = 19.2, rf = 1 - 295.0 / 3900; struct { const char* n; const char* c; int m; double lo, hi; } bw[] = {
    {"reads in a row, bank groups in turn", "4800B,clk=2400,ch=1", 0, peak * rf * 0.93, peak * rf}, {"the same on two channels", "4800B,clk=2400,ch=2", 0, 2 * peak * rf * 0.93, 2 * peak * rf},
    {"reads of one row (tCCD_L)", "4800B,clk=2400,ch=1,map=row", 3, peak * rf * 8 / 12 * 0.93, peak * rf * 8 / 12 * 1.01}, {"writes in a row, bank groups in turn", "4800B,clk=2400,ch=1", 1, peak * rf * 0.88, peak * rf},
    {"a new row of one bank each time (tRC)", "4800B,clk=2400,ch=1,hash=0", 2, peak * rf * 8 / 116 * 0.95, peak * rf * 8 / 116 * 1.01}};
  for (auto& b : bw) { Ddr5 d(b.c); double g = stream(d, b.m); CHECK(g >= b.lo && g <= b.hi, "%s: %.2f GB/s, expected %.2f to %.2f", b.n, g, b.lo, b.hi); printf("bandwidth, %-40s %5.2f GB/s (possible %.2f)\n", b.n, g, b.hi); }

  // ------------------------------------------------------------------------------------------------- scheduling under heavy load
  // 32 banks allow a new row every 1.5 ns and tFAW one every 3.3 ns (4800), so with a full queue the data bus and its turns are the limit: at least 55 % of the peak
  for (auto c : {"4800B,clk=1200,ch=1", "4800B,clk=1200,ch=2", "6400A,clk=1200,ch=1,map=row"}) { double last = 0, top = Ddr5(c).c.rate * 4e-3 * Ddr5(c).c.ch; printf("random lines, 4/8/16/32 open reads, %-28s", c);
    for (int o : {4, 8, 16, 32}) { Ddr5 d(c); double g = load(d, o); printf(" %5.1f", g); CHECK(g >= last * 0.97, "%d open reads are slower than half of them: %.1f and %.1f GB/s", o, g, last); last = g; }
    printf(" GB/s of %.1f\n", top); CHECK(last >= top * (Ddr5(c).c.ch == 1 ? 0.55 : 0.4), "only %.1f of %.1f GB/s with 32 open reads", last, top); }
  { Ddr5 d("4800B,clk=2400,ch=1,hash=0,refresh=off,front=0,back=0"); uint64_t t = 0, tag = 1, asked = 0, came = 0;                       // one row without end, and one read of another row in the same bank
    for (; t < 20000 && !came; t++) { while (d.chan[0].rd.size() < 16) d.read(t, 512 * (tag % 64), tag), tag++; if (t == 5000) { asked = t; d.read(t, 1ull << 19, 0); } d.tick(t); for (auto& x : d.done) if (!x.first) came = x.second; d.done.clear(); }
    double ns = (came - asked) / 2.4; CHECK(came && ns > 480 && ns < 640, "a read waited %.0f ns behind row hits", ns); printf("a read behind endless row hits of its bank waits %.0f ns (limit 500 ns, then PRE, ACT, RD)\n", ns); }

  // ----------------------------------------------------------------------------- does the checker see a model with one wrong value?
  struct { const char* n; int Ddr5::* p; const char* c; int by; } mut[] = {{"tRCD", &Ddr5::RCD, "ch=1", 1}, {"tRP", &Ddr5::RP, "ch=1", 1}, {"tRAS", &Ddr5::RAS, "ch=1,page=closed", 1}, {"tWR", &Ddr5::WR, "ch=1", 1}, {"tRTP", &Ddr5::RTP, "ch=1,hash=0", 1}, {"tRRD_S", &Ddr5::RRDS, "ch=1", 1},
    {"tRRD_L", &Ddr5::RRDL, "ch=1", 1}, {"tFAW", &Ddr5::FAW, "ch=1,width=16", 1}, {"tCCD_S", &Ddr5::CCDS, "ch=1", 1}, {"tCCD_L", &Ddr5::CCDL, "ch=1,map=row", 1}, {"tCCD_L_WR", &Ddr5::CCDLW, "ch=1,map=row", 1}, {"tWTR_S", &Ddr5::WTRS, "ch=1", 1}, {"tWTR_L", &Ddr5::WTRL, "ch=1", 1}, {"read to write", &Ddr5::RTW, "ch=1", 1},
    {"tRFC", &Ddr5::RFC, "ch=1", 1}, {"tREFI", &Ddr5::REFI, "ch=1", -1600}};
  const int NM = sizeof mut / sizeof *mut; int found = 0, tried = 0; std::vector<int> hit(NM);
  parallel(NM, [&](int i) { auto& m = mut[i]; for (auto r : {"4800B", "6400C", "3200A"}) { Ddr5 d(std::string(r) + ",clk=2400," + m.c); d.*(m.p) -= m.by; seed = 99; hit[i] += traffic(d, rules(r), N).bad; } });
  for (auto& m : mut) { if (hit[tried++]) found++; else CHECK(false, "%s one cycle too short was not noticed", m.n); }
  printf("models with one wrong value: %d of %d noticed\n", found, tried);
  printf("%s\n", errs ? "FAILED" : "PASS"); return errs != 0;
}
