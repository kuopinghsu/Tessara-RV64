// Reference model for the RISC-V architecture tests: Spike with the choices that the specification leaves to Tessara-RV64.
// Takes the options with which the test framework calls the Sail model:
//   --version, --test-signature=FILE, --signature-granularity N, --config FILE (ignored), --trace-output FILE, ELF
#define private public
#define protected public
#include "riscv/processor.h"
#include "riscv/mmu.h"
#include "riscv/sim.h"
#include "spike_tessara_rv64.h"
#undef private
#undef protected
#include <cstring>
#include <iostream>

int main(int argc, char** argv) {
  std::string sig, gran = "8", elf, log;
  for (int i = 1; i < argc; i++) {
    std::string a = argv[i];
    if (a == "--version") { puts("0.10"); return 0; }           // the Sail version the framework asks for
    else if (a.rfind("--test-signature=", 0) == 0) sig = a.substr(17);
    else if (a == "--signature-granularity") gran = argv[++i];
    else if (a == "--trace-output") log = argv[++i];
    else if (a == "--config") i++;
    else if (a[0] != '-') elf = a;
  }
  cfg_t cfg;
  cfg.isa = "rv64imafdc_zicsr_zifencei_zicntr_zihpm_zba_zbb_zbs_zicond_sstc_svade";   // as in sim/cosim.cpp
  cfg.priv = "MSU"; cfg.pmpregions = 16; cfg.pmpgranularity = 4096; cfg.trigger_count = 0; cfg.hartids = {0};
  const reg_t base = 0x80000000, size = 64 << 20;
  cfg.mem_layout = {mem_cfg_t(base, size)};
  std::vector<std::pair<reg_t, abstract_mem_t*>> mems = {{base, new mem_t(size)}};
  std::vector<std::string> args = {elf};
  if (!sig.empty()) args.insert(args.begin(), {"+signature=" + sig, "+signature-granularity=" + gran});
  sim_t s(&cfg, false, mems, {}, false, args, debug_module_config_t(), log.empty() ? nullptr : log.c_str(), true, nullptr, false, nullptr, 20000000ull);
  processor_t* p = s.get_core(0);
  auto* st = p->get_state();
  p->set_max_vaddr_bits(39);
  tessara_rv64_choices(p);
  for (auto& e : st->pmpaddr) { e->val = 0; e->cfg = 0; }        // no access for S and U after reset
  st->stimecmp->write(~reg_t(0));
  const uint64_t never = ~0ull;                                  // no timer interrupt pending; for these runs the framework does not use RVMODEL_BOOT
  s.mmio_store(0x2004000, 8, (const uint8_t*)&never);
  if (!log.empty()) s.configure_log(true, true);
  return s.run();
}
