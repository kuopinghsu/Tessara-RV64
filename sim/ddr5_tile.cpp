// Pictures stored in rows against pictures stored in tiles, on the DDR5 model of the testbench (ddr5.h), without the core.
//
// An engine with a limited number of open reads sends the cache lines of typical picture work as fast as the memory takes them.
// The tile of 256 bytes x 8 rows (2 KiB) is the format of the vector graphics core vg.dev; other sizes are there for comparison.
//   ddr5_tile [csv]        csv: one line for each run, for scripts
#include "ddr5.h"
#include <cmath>
#include <cstring>
#include <list>
#include <memory>
#include <random>
#include <thread>
#include <unordered_map>
#include <unordered_set>

struct Layout { const char* name; int tb, th; };                         // bytes and rows of a tile; 0: rows
static const Layout LAY[] = {{"rows", 0, 0}, {"64B x 4", 64, 4}, {"128B x 8", 128, 8}, {"256B x 8", 256, 8}, {"256B x 16", 256, 16}, {"256B x 32", 256, 32}, {"512B x 64", 512, 64}};
struct Pic {                                                            // 4 bytes for each pixel
  uint64_t base; int w, h; const Layout* l; uint64_t stride;
  Pic(uint64_t b, int w_, int h_, const Layout* l_) : base(b), w(w_), h(h_), l(l_) { uint64_t u = l->tb ? l->tb : 64; stride = (w * 4 + u - 1) / u * u; }
  uint64_t size() const { return stride * (l->tb ? (h + l->th - 1) / l->th * l->th : h); }
  uint64_t at(int x, int y) const { uint64_t xb = x * 4ull;
    return l->tb ? base + uint64_t(y / l->th) * l->th * stride + xb / l->tb * l->tb * l->th + uint64_t(y % l->th) * l->tb + xb % l->tb : base + y * stride + xb; }
};
struct Op { uint64_t line; bool wr; };
struct Cache {                                                          // lines that the engine still has, least recently used one leaves
  size_t n; std::list<uint64_t> q; std::unordered_map<uint64_t, std::list<uint64_t>::iterator> m;
  explicit Cache(size_t n_) : n(n_) {}
  bool hit(uint64_t l) { auto i = m.find(l); if (i != m.end()) { q.splice(q.begin(), q, i->second); return true; }
    q.push_front(l); m[l] = q.begin(); if (q.size() > n) { m.erase(q.back()); q.pop_back(); } return false; }
};
static const char* PAT[] = {"display, row by row", "read in columns", "fill rectangles 64x64", "blend glyphs 16x16", "read blocks 16x16", "draw image, turned 30"};
static const int NP = 6;

static std::vector<Op> traffic(int p, const Layout* l, int W, int H) {
  std::vector<Op> v; Pic a(0, W, H, l), b((a.size() + 0xffff) & ~0xffffull, W, H, l); std::mt19937 r(5); size_t want = 40000;
  auto rnd = [&](int n) { return int(r() % n); };
  if (p == 0) for (int y = 0; y < H && v.size() < want; y++) for (int x = 0; x < W; x += 16) v.push_back({a.at(x, y) >> 6, false});
  if (p == 1) for (int x = 0; x < W && v.size() < want; x += 16) for (int y = 0; y < H; y++) v.push_back({a.at(x, y) >> 6, false});
  if (p == 2) while (v.size() < want) { int x = rnd(W / 16 - 4) * 16, y = rnd(H - 64); for (int j = 0; j < 64; j++) for (int i = 0; i < 64; i += 16) v.push_back({a.at(x + i, y + j) >> 6, true}); }
  if (p == 3 || p == 4) while (v.size() < want) { int x = rnd(W - 16), y = rnd(H - 16);          // not aligned: one or two lines in each row
    for (int w = 0; w < (p == 3 ? 2 : 1); w++) for (int j = 0; j < 16; j++) { uint64_t m = a.at(x, y + j) >> 6, n = a.at(x + 15, y + j) >> 6; v.push_back({m, w == 1}); if (n != m) v.push_back({n, w == 1}); } }
  if (p == 5) { Cache c(256); double co = std::cos(M_PI / 6), si = std::sin(M_PI / 6);              // 16 KiB of texels; the target is drawn in blocks of 64 x 8 pixels
    for (int ty = 0; ty < H && v.size() < want; ty += 8) for (int tx = 0; tx < W; tx += 64) for (int j = 0; j < 8 && ty + j < H; j++) for (int x = tx; x < tx + 64; x += 16) { bool any = false;
      for (int i = 0; i < 16; i++) { double u = co * (x + i - W / 2) + si * (ty + j - H / 2) + W / 2, w = -si * (x + i - W / 2) + co * (ty + j - H / 2) + H / 2; int su = int(std::floor(u)), sv = int(std::floor(w));
        for (int k = 0; k < 4; k++) { int xx = su + (k & 1), yy = sv + (k >> 1); if (xx < 0 || yy < 0 || xx >= W || yy >= H) continue; any = true; uint64_t q = a.at(xx, yy) >> 6; if (!c.hit(q)) v.push_back({q, false}); } }
      if (any) v.push_back({b.at(x, ty + j) >> 6, true}); } }
  return v;
}
struct Res { double gbs, hit, act, lat, lines, peak; };
static Res run(const std::string& cfg, const std::vector<Op>& v, int open) {
  Ddr5 d(cfg); uint64_t cyc = 0; size_t i = 0; std::vector<uint64_t> due; uint64_t seen = 0, reads = 0, last = 0; int out = 0;
  std::vector<uint64_t> back;                                            // first beat of the reads that are on their way
  while (i < v.size() || out || d.busy()) {
    d.tick(cyc); for (auto& x : d.done) back.push_back(x.second); d.done.clear();
    for (size_t k = 0; k < back.size();) if (back[k] <= cyc) { out--; seen++; back[k] = back.back(); back.pop_back(); } else k++;
    if (i < v.size()) { const Op& o = v[i];                              // one request for each cycle, in order
      if (o.wr ? d.wr_room(0) : out < open && d.rd_room()) { if (o.wr) d.write(cyc, o.line << 6); else { d.read(cyc, o.line << 6, ++reads); out++; } i++; } }
    last = cyc++; if (cyc > 2000000000) { printf("does not end\n"); exit(1); }
  }
  if (seen != reads || reads != d.st.rd) { printf("lost reads\n"); exit(1); }
  double k = double(d.st.how[0] + d.st.how[1] + d.st.how[2]); if (!k) k = 1;
  return {v.size() * 64.0 / (last * 1000.0 / d.c.clk), 100 * d.st.how[0] / k, 1000.0 * d.st.act / k, d.ns_of(double(d.st.lat) / (d.st.rd ? d.st.rd : 1)), double(v.size()), d.c.rate * 4e-3 * d.c.ch};
}
static void check() {                                                   // every pixel has its own place inside the picture, and the 2 KiB tile is the one of vg.dev
  for (auto& l : LAY) { Pic p(0, 200, 70, &l); std::unordered_set<uint64_t> s;
    for (int y = 0; y < p.h; y++) for (int x = 0; x < p.w; x++) { uint64_t a = p.at(x, y); if (a % 4 || a >= p.size() || !s.insert(a).second) { printf("layout %s is wrong\n", l.name); exit(1); }
      if (l.tb == 256 && l.th == 8) { int64_t xb = 4 * x, want = int64_t(y >> 3) * 8 * int64_t(p.stride) + (xb >> 8) * 2048 + (y & 7) * 256 + (xb & 255); if (int64_t(a) != want) { printf("not VG_TILED_OFFSET\n"); exit(1); } } } }
}
int main(int argc, char** argv) {
  bool csv = argc > 1 && !strcmp(argv[1], "csv"); check();
  struct Mem { const char *name, *cfg; }; static const Mem MEM[] = {{"2 channels, map bg", "4800B,clk=1200,ch=2,map=bg"}, {"2 channels, map row", "4800B,clk=1200,ch=2,map=row"}, {"2 channels, map bg, channel hashed", "4800B,clk=1200,ch=2,map=bg,chhash=1"}, {"2 channels, map row, channel hashed", "4800B,clk=1200,ch=2,map=row,chhash=1"}, {"1 channel, map bg", "4800B,clk=1200,ch=1,map=bg"}, {"1 channel, map row", "4800B,clk=1200,ch=1,map=row"}};
  struct Job { int m, w, o, p, l; Res r; }; std::vector<Job> J;
  for (int m = 0; m < int(sizeof MEM / sizeof *MEM); m++) for (int w : {1920, 2048}) for (int o : {4, 32}) for (int p = 0; p < NP; p++) for (int l = 0; l < int(sizeof LAY / sizeof *LAY); l++) J.push_back({m, w, o, p, l, {}});
  std::vector<std::thread> T; for (int k = 0; k < 3; k++) T.emplace_back([&, k] { for (size_t i = k; i < J.size(); i += 3) { auto& j = J[i]; j.r = run(MEM[j.m].cfg, traffic(j.p, &LAY[j.l], j.w, 1080), j.o); } }); for (auto& t : T) t.join();
  if (csv) { printf("memory,width,open,pattern,layout,gbs,hit,act,lat,lines,peak\n"); for (auto& j : J) printf("%s,%d,%d,%s,%s,%.3f,%.2f,%.1f,%.1f,%.0f,%.1f\n", MEM[j.m].cfg + 15, j.w, j.o, PAT[j.p], LAY[j.l].name, j.r.gbs, j.r.hit, j.r.act, j.r.lat, j.r.lines, j.r.peak); return 0; }
  for (int m = 0; m < int(sizeof MEM / sizeof *MEM); m++) for (int o : {32, 4}) {
    printf("\nDDR5-4800B, %s, 1920 x 1080 pixels, %d open reads: GB/s (row hits %%)\n%-24s", MEM[m].name, o, ""); for (auto& l : LAY) printf("%15s", l.name);
    for (int p = 0; p < NP; p++) { printf("\n%-24s", PAT[p]); for (auto& j : J) if (j.m == m && j.w == 1920 && j.o == o && j.p == p) printf("%9.1f (%3.0f)", j.r.gbs, j.r.hit); } printf("\n"); }
}
