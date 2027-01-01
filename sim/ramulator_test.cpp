// ============================================================================
// The controller of ddr5.h and that of Ramulator 2 against each other (make ramulator-test):
//   - the timing values of both for all speeds and devices
//   - every command of Ramulator against the rules of ddr5_check.h, every command of ddr5.h against the DRAM of Ramulator
//   - models with one wrong value, which the DRAM of Ramulator has to find
//   - latency and bandwidth of both under the same load
// ============================================================================
#include "ddr5_check.h"
#include <memory>
struct RamReferee; RamReferee* ram_referee(const Ddr5& d); int ram_timing(RamReferee* r, const char* name); std::string ram_command(RamReferee* r, const std::string& n, int64_t t, const Ddr5::Loc& a);
static int errs = 0;
#define CHECK(ok, ...) do { if (!(ok)) { errs++; printf("  FAILED: "); printf(__VA_ARGS__); printf("\n"); } } while (0)
typedef std::unique_ptr<Ddr5> P;

struct Watch {                                                         // the commands of a model on their way to the DRAM of Ramulator, one for each channel
  struct Ch { RamReferee* r; bool have = false; std::string n; T t = 0; Ddr5::Loc a{}; }; std::vector<Ch> ch; int bad = 0; std::string first; uint64_t n = 0;
  explicit Watch(const Ddr5& d) { for (int i = 0; i < d.c.ch; i++) { ch.emplace_back(); ch.back().r = ram_referee(d); } }
  void give(Ch& c, const std::string& s) { n++; std::string e = ram_command(c.r, s, c.t, c.a); if (!e.empty() && !bad++) first = e + " at " + std::to_string(c.t); c.have = false; }
  void operator()(const std::string& s, T t, const Ddr5::Loc& a) {     // an access is held back until it is known whether it closes the row
    auto& c = ch[a.ch]; if (s == "AP") { give(c, c.n + "A"); return; } if (c.have) give(c, c.n);
    c.n = s; c.t = t; c.a = a; c.have = true; if (s != "RD" && s != "WR") give(c, s); }
};

int main(int argc, char** argv) {
  uint64_t N = argc > 1 ? strtoull(argv[1], 0, 0) : 24000; int n = 0;
  for (auto& r : RULES) for (int gb : {8, 16, 24, 32}) for (int w : {8, 16}) { Ddr5 d(std::string(r.name) + ",ranks=2,gb=" + std::to_string(gb) + ",width=" + std::to_string(w)); auto k = ram_referee(d);
    struct { const char* n; int v; } t[] = {{"nCL", d.CL}, {"nCWL", d.CWL}, {"nRCD", d.RCD}, {"nRP", d.RP}, {"nRAS", d.RAS}, {"nRC", d.RC}, {"nWR", d.WR}, {"nRTP", d.RTP}, {"nRRDS", d.RRDS}, {"nRRDL", d.RRDL}, {"nFAW", d.FAW}, {"nCCDS", d.CCDS}, {"nCCDL", d.CCDL}, {"nCCDM", d.CCDL},
      {"nCCDS_WR", d.CCDS}, {"nCCDL_WR", d.CCDLW}, {"nCCDM_WR", d.CCDLW}, {"nWTRS", d.WTRS}, {"nWTRL", d.WTRL}, {"nWTRM", d.WTRL}, {"nRTW", d.RTW}, {"nRFC", d.RFC}, {"nREFI", d.REFI}, {"nBL", Ddr5::BL}, {"nPPD", Ddr5::PPD}, {"nCS", Ddr5::CS}, {"rate", d.c.rate}};
    for (auto& x : t) { n++; CHECK(ram_timing(k, x.n) == x.v, "%s, %d Gbit x%d: %s is %d and %d in Ramulator", r.name, gb, w, x.n, x.v, ram_timing(k, x.n)); } }
  printf("timing values of both: %d compared, %s\n", n, errs ? "FAILED" : "all equal");

  const char* conf[] = {"", "clk=2000", "ch=1,ranks=2,clk=1500", "ranks=4,ch=1,clk=3000", "width=16,ch=1", "gb=8,width=16,ch=1,clk=1200", "gb=24,ch=1", "gb=32", "page=closed,ch=1", "page=closed,ranks=2,clk=2500", "map=row,ch=1", "map=bank,ch=1,clk=1000", "hash=0,ch=1", "refresh=off,ch=1",
    "rq=4,wq=9,whi=8,wlo=2,ch=1", "front=0,back=0,ch=1", "ch=4,clk=300", "clk=100,ch=1", "ch=4,chhash=1,clk=1200"};
  const int NC = sizeof conf / sizeof *conf, NR = sizeof RULES / sizeof *RULES;
  { uint64_t cmds = 0, reads = 0, extra = 0; int runs = 0, wrong = 0;
    std::vector<Result> res(NC * NR); parallel(NC * NR, [&](int i) { auto& r = RULES[i / NC]; P d(Ddr5::make(std::string(r.name) + ",model=ramulator," + conf[i % NC])); seed = 1 + i * 7919; res[i] = traffic(*d, r, N); });
    for (auto& r : RULES) for (auto c : conf) { Result& q = res[runs]; runs++; cmds += q.cmds; reads += q.reads; extra += q.extra;
      if (q.bad || q.lost) { wrong++; CHECK(false, "%s,%s: %d violations, first: %s%s", r.name, c, q.bad, q.first.c_str(), q.lost ? "; a read was lost, doubled or early" : ""); } }
    printf("Ramulator's commands under the rules of ddr5_check.h: %d of %d configurations keep all (%" PRIu64 " commands, %" PRIu64 " reads answered once; %" PRIu64 " PRE to banks that close by themselves already)\n", runs - wrong, runs, cmds, reads, extra); }
  { uint64_t cmds = 0; int runs = 0, wrong = 0;
    std::vector<Watch> res; for (auto& r : RULES) for (auto c : conf) res.emplace_back(Ddr5(std::string(r.name) + "," + c));
    parallel(NC * NR, [&](int i) { auto& r = RULES[i / NC]; Ddr5 d(std::string(r.name) + "," + conf[i % NC]); seed = 5 + i * 7919; traffic(d, r, N, std::ref(res[i])); });
    for (auto& r : RULES) for (auto c : conf) { Watch& w = res[runs]; runs++; cmds += w.n; if (w.bad) { wrong++; CHECK(false, "%s,%s: %d refused, first: %s", r.name, c, w.bad, w.first.c_str()); } }
    printf("commands of ddr5.h at the DRAM of Ramulator: %d of %d configurations keep all of its rules (%" PRIu64 " commands)\n", runs - wrong, runs, cmds); }
  struct { const char* n; int Ddr5::* p; const char* c; } mut[] = {{"tRCD", &Ddr5::RCD, "ch=1"}, {"tRP", &Ddr5::RP, "ch=1"}, {"tRAS", &Ddr5::RAS, "ch=1,page=closed"}, {"tWR", &Ddr5::WR, "ch=1"}, {"tRTP", &Ddr5::RTP, "ch=1,hash=0"}, {"tRRD_S", &Ddr5::RRDS, "ch=1"}, {"tRRD_L", &Ddr5::RRDL, "ch=1"}, {"tFAW", &Ddr5::FAW, "ch=1,width=16"},
    {"tCCD_S", &Ddr5::CCDS, "ch=1"}, {"tCCD_L", &Ddr5::CCDL, "ch=1,map=row"}, {"tCCD_L_WR", &Ddr5::CCDLW, "ch=1,map=row"}, {"tWTR_S", &Ddr5::WTRS, "ch=1"}, {"tWTR_L", &Ddr5::WTRL, "ch=1"}, {"read to write", &Ddr5::RTW, "ch=1"}, {"tRFC", &Ddr5::RFC, "ch=1"}};
  const int NM = sizeof mut / sizeof *mut; int found = 0, tried = 0; std::vector<int> hit(NM);
  for (auto& m : mut) { for (auto r : {"4800B", "6400C", "3200A"}) { Ddr5 d(std::string(r) + ",clk=2400," + m.c); Watch w(d); d.*(m.p) -= 1; seed = 99; traffic(d, rules(r), 6 * N, std::ref(w)); hit[tried] += w.bad; if (hit[tried]) break; }
    if (hit[tried++]) found++; else CHECK(false, "%s one cycle too short was not noticed", m.n); }
  printf("models with one wrong value: the DRAM of Ramulator finds %d of %d\n", found, tried);

  // ------------------------------------------------------------------------------------------------------------ side by side
  auto both = [&](const std::string& c, auto f) { P a(Ddr5::make(c + ",model=own")), b(Ddr5::make(c + ",model=ramulator")); double x = f(*a), y = f(*b); return std::pair<double, double>(x, y); };
  printf("%-58s %9s %9s\n", "", "ddr5.h", "Ramulator");
  struct { const char* n; uint64_t pa; } lat[] = {{"latency, closed bank, tCK", 0}, {"latency, row hit", 512}, {"latency, row conflict", 1ull << 19}};
  std::vector<double> la[2]; for (int k = 0; k < 2; k++) { P d(Ddr5::make(std::string("4800B,clk=2400,front=0,back=0,ch=1,hash=0,refresh=off") + (k ? ",model=ramulator" : ",model=own"))); uint64_t t = 100; for (auto& l : lat) la[k].push_back(one(*d, t, l.pa)); }
  for (int i = 0; i < 3; i++) { printf("%-58s %9.0f %9.0f\n", lat[i].n, la[0][i], la[1][i]); CHECK(la[0][i] == la[1][i], "%s differs", lat[i].n); }
  struct { const char* n; const char* c; int m; double tol; } st[] = {{"reads in a row, 1 channel, GB/s", "4800B,clk=2400,ch=1", 0, 0.03}, {"reads in a row, 2 channels", "4800B,clk=2400", 0, 0.03}, {"writes in a row, 1 channel", "4800B,clk=2400,ch=1", 1, 0.05}, {"reads of one row (tCCD_L)", "4800B,clk=2400,ch=1,map=row", 3, 0.03},
    {"a new row of one bank each time (tRC)", "4800B,clk=2400,ch=1,hash=0", 2, 0.03}, {"reads in a row, 6400B, 2 channels, 2 ranks", "6400B,clk=2400,ranks=2", 0, 0.05}, {"the same without refresh", "6400B,clk=2400,ranks=2,refresh=off", 0, 0.01}};
  for (auto& x : st) { auto g = both(x.c, [&](Ddr5& d) { return stream(d, x.m, 100000); }); printf("%-58s %9.2f %9.2f\n", x.n, g.first, g.second); CHECK(std::abs(g.first / g.second - 1) <= x.tol, "%s: more than %.0f %% apart", x.n, 100 * x.tol); }
  for (auto c : {"4800B,clk=1200,ch=1", "4800B,clk=1200,ch=2", "6400A,clk=1200,ch=1,map=row", "4800B,clk=1200,ch=1,page=closed"}) for (int o : {1, 4, 8, 16, 32}) { auto g = both(c, [&](Ddr5& d) { return load(d, o, 100000); });
    printf("random lines, %2d open reads, %-29s %9.2f %9.2f\n", o, c, g.first, g.second); CHECK(std::abs(g.first / g.second - 1) <= 0.25, "more than 25 %% apart"); }
  printf("%s\n", errs ? "FAILED" : "PASS"); return errs != 0;
}
