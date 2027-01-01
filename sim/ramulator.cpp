// ============================================================================
// Ramulator 2 (https://github.com/CMU-SAFARI/ramulator2) behind the interface of ddr5.h: --ddr5 4800B, the default controller
//
// Everything around the controller is that of ddr5.h: parameters, map from addresses to banks, room in the queues, time on the way in
// and out, clocks.  Between them, one GenericDDR controller of Ramulator for each channel with its own timing rules.  It differs from
// the controller of ddr5.h in these points:
//   - writes start as soon as no read waits, not after a pause (idle), and a request is never protected from row hits behind it (starve)
//   - a request that opened a row keeps it until it is served
//   - page=closed closes a row after one access, also if more requests to it wait
//   - the refreshes of all ranks fall on the same time
// Linked with lib.o of ramulator.sh, which also writes the configurations into LV_RAMULATOR_CFG.
// ============================================================================
#include "ddr5.h"
#include <deque>
#include <mutex>
#include <stdexcept>
#include <unordered_map>
#include "ramulator/base/config.h"
#include "ramulator/base/factory.h"
#include "ramulator/base/request.h"
#include "ramulator/controller/controller_base.h"
#include "ramulator/controller/plugin/i_controller_plugin.h"
#include "ramulator/dram/device.h"
#include "ramulator/frontend/i_frontend.h"
#include "ramulator/memory_system/i_memory_system.h"
using Ramulator::ConfigNode;

namespace {
struct RamDdr5;
RamDdr5* making; std::mutex one;                                                      // the object whose controllers are being created

// what one controller is made of, from the file for this speed and device
ConfigNode controller(const Ddr5& d) {
  auto& c = d.c; std::string f = std::string(LV_RAMULATOR_CFG) + "/" + std::to_string(c.rate) + c.bin + "_" + std::to_string(c.gb) + "Gb_x" + std::to_string(c.width) + ".yaml";
  ConfigNode k = Ramulator::Config::parse_config_file(f)["memory_system"]["controllers"].seq().at(0), dram = k["dram"], org = dram["org"], part;
  auto n = org["count"].seq(); n.at(1) = ConfigNode(c.ranks); org.set("count", n); dram.set("org", org); k.set("dram", dram);
  k.set("read_buffer_size", c.rq); k.set("write_buffer_size", c.wq);   // writes from whi waiting ones down to wlo; the controller compares with > and <
  k.set("wr_high_watermark", (c.whi - 0.5) / c.wq); k.set("wr_low_watermark", (c.wlo + 0.5) / c.wq);
  if (c.refresh == "off") { ConfigNode r; r.set("impl", "NoRefresh"); k.set("refresh_manager", r); }
  if (c.page == "closed") { ConfigNode r; r.set("impl", "ClosedCAP"); r.set("cap", 1); k.set("row_policy", r); }
  part.set("impl", "lv_watch"); k.set("controller_plugins", ConfigNode::Seq{part});
  return k;
}

struct RamDdr5 : Ddr5 {
  struct In { uint64_t line, tag, cyc; Loc a; T in; bool wr; };
  struct Side { std::deque<In> in; int rd = 0, wr = 0; std::unordered_map<int64_t, int> how; bool last = false; std::vector<T> act; };      // under way to the controller; reads and writes whose access has not begun
  std::vector<Side> side; T now = 0; Ramulator::IFrontEnd* front; Ramulator::IMemorySystem* mem;

  explicit RamDdr5(const std::string& s) : Ddr5(s), side(c.ch) {
    for (auto k : {"cl", "rcd", "rp", "idle", "starve"}) if (given.find(std::string(" ") + k + " ") != std::string::npos) bad(std::string("model=ramulator has no parameter ") + k);
    for (auto& h : side) h.act.assign(c.ranks * nbk, 0);
    ConfigNode cfg, ms, fe, map; fe.set("impl", "External"); fe.set("clock_ratio", 1); map.set("impl", "PassThroughChannelMapper");
    ms.set("impl", "GenericDRAM"); ms.set("clock_ratio", 1); ms.set("channel_mapper", map);
    std::lock_guard<std::mutex> lock(one);
    try {
      ms.set("controllers", ConfigNode::Seq(c.ch, controller(*this))); cfg.set("frontend", fe); cfg.set("memory_system", ms);
      making = this; front = Ramulator::Factory::create_frontend(cfg); mem = Ramulator::Factory::create_memory_system(cfg);
      front->connect_memory_system(mem); mem->connect_frontend(front);
      if (mem->get_tx_bytes() != 64) throw std::runtime_error("a burst is not 64 bytes");
    } catch (const std::exception& e) { fprintf(stderr, "Ramulator: %s\n", e.what()); exit(2); }
  }
  bool rd_room() const override { for (auto& h : side) if (h.rd >= c.rq) return false; return true; }
  bool wr_room(size_t under_way) const override { for (auto& h : side) if (h.wr + under_way >= (size_t)c.wq) return false; return true; }
  bool busy() const override { for (auto& h : side) if (h.rd || h.wr) return true; return false; }
  void read(uint64_t cyc, uint64_t pa, uint64_t tag) override { Loc a = where(pa); side[a.ch].in.push_back({pa >> 6, tag, cyc, a, tick_of(cyc + cfront), false}); side[a.ch].rd++; st.rd++; }
  void write(uint64_t cyc, uint64_t pa) override { Loc a = where(pa); side[a.ch].in.push_back({pa >> 6, 0, cyc, a, tick_of(cyc + cfront), true}); side[a.ch].wr++; st.wr++; }

  void send(const In& i) {
    Ramulator::Request q(Ramulator::Addr_t(i.line << 6), i.wr ? Ramulator::Request::Type::Write : Ramulator::Request::Type::Read);
    q.addr_vec = {i.a.ch, i.a.rank, i.a.bg, i.a.ba, int(i.a.row), i.a.col}; q.source_id = 0; q.size_bytes = 64;
    q.callback = [this, ch = i.a.ch, wr = i.wr, tag = i.tag, cyc = i.cyc](Ramulator::Request& r) {
      bool early = r.command < 0;                                      // no command was needed: read from a waiting write, or write joined with one
      if (wr) { side[ch].wr--; if (early) st.merged++; return; }
      if (early) { side[ch].rd--; st.fwd++; }
      finish(cyc, tag, cyc_of(now) + cback); };                        // called at the end of the burst
    if (!mem->send(q)) { fprintf(stderr, "Ramulator: a queue is full\n"); exit(2); }                                        // rd_room() and wr_room() prevent it
  }
  void tick(uint64_t cyc) override {
    for (T end = tick_of(cyc); now <= end; now++) { for (auto& h : side) while (!h.in.empty() && h.in.front().in <= now) { send(h.in.front()); h.in.pop_front(); } mem->tick(); }
  }
  void issued(int ch, int kind, const Ramulator::Request& r) {         // every command of the controllers
    auto at = [&](int i) { return r.addr_vec[i] < 0 ? 0 : r.addr_vec[i]; }; auto& h = side[ch]; int64_t id = r.type_id >= 0 ? r.id : -1;
    Loc a{ch, at(1), at(2), at(3), r.addr_vec[4], at(5)}; T& act = h.act[(a.rank * nbg + a.bg) * nba + a.ba];
    switch (kind) {
      case 0: act = now; st.act++; if (id >= 0) h.how[id] = std::max(h.how[id], 1); say("ACT", now, a); break;
      case 1: if (id >= 0) h.how[id] = 2; say("PRE", now, a); break;
      case 2: say("PREA", now, a); break;
      case 7: st.ref++; say("REF", now, a); break;
      case 3: case 4: case 5: case 6: { bool wr = !(kind & 1); auto i = h.how.find(id); st.how[i == h.how.end() ? 0 : i->second]++; if (i != h.how.end()) h.how.erase(i);
        if (!wr) h.rd--; if (wr != h.last) { st.turns++; h.last = wr; } st.bus += BL; say(wr ? "WR" : "RD", now, a);
        if (kind >= 5) say("AP", std::max(act + 1 + RAS, now + 1 + (wr ? CWL + BL + WR : RTP)), a); break; }
      default: throw std::runtime_error("unexpected command");
    }
  }
};
}  // namespace

namespace Ramulator {
class LvWatch : public IControllerPlugin, public Implementation {
  RAMULATOR_REGISTER_IMPLEMENTATION(IControllerPlugin, LvWatch, "lv_watch")
  RamDdr5* m = nullptr; ControllerBase* ctrl = nullptr; std::vector<int> kind;
  void init() override {
    m = making; ctrl = cast_parent<ControllerBase>(); auto& s = *ctrl->m_device.m_spec; kind.assign(s.command_names.size(), -1);
    const char* n[] = {"ACT", "PREpb", "PREab", "RD", "WR", "RDA", "WRA", "REFab"}; for (int i = 0; i < 8; i++) kind[s.get_command_id(n[i])] = i;
  }
  void on_issue(const Request& r) override { m->issued(ctrl->m_channel_id, kind.at(r.command), r); }
};
}  // namespace Ramulator

[[maybe_unused]] static const bool linked = (Ddr5::other() = [](const std::string& s) -> Ddr5* { return new RamDdr5(s); }, true);

// The DRAM of Ramulator as a referee for the commands of the other model: the first one that it does not allow, or "".
struct RamReferee {
  Ramulator::DRAMDevice dev; std::vector<int> id;
  explicit RamReferee(const Ddr5& d) { dev.init(Ramulator::DRAMSpec::create("DDR5", controller(d))); dev.set_channel_id(0);
    for (auto n : {"ACT", "RD", "WR", "PREpb", "PREab", "REFab", "RDA", "WRA"}) id.push_back(dev.m_spec->get_command_id(n)); }
};
RamReferee* ram_referee(const Ddr5& d) { return new RamReferee(d); }
int ram_timing(RamReferee* r, const char* name) { return r->dev.m_spec->get_timing_value(name); }
std::string ram_command(RamReferee* r, const std::string& n, int64_t t, const Ddr5::Loc& a) {
  static const char* const N[] = {"ACT", "RD", "WR", "PRE", "PREA", "REF", "RDA", "WRA"}; int k = 0; while (n != N[k]) k++;
  std::string e; bool all = k == 4 || k == 5, col = k == 1 || k == 2 || k > 5;
  Ramulator::AddrVec_t v = {0, a.rank, all ? -1 : a.bg, all ? -1 : a.ba, k == 0 || col ? int(a.row) : -1, col ? a.col : -1};
  t += 1000;                                                           // its clock starts at 1, and old commands count from there
  if (k != 3 && k != 4 && r->dev.get_preq_command(r->id[k], v, t) != r->id[k]) e = n + " needs another command first";
  else if (!r->dev.check_timing(r->id[k], v, t)) e = n + " too early";
  r->dev.issue_command(r->id[k], v, t); return e;
}
