// What the specification leaves to the implementation: Tessara-RV64's choices, for Spike.  Used by the lockstep comparison (cosim.cpp)
// and by the reference model of the architecture tests (sw/archtest/ref.cpp).  Include after Spike's processor.h.
#pragma once
#include <memory>

#define TESSARA_RV64_ISA "rv64imafdc_zicsr_zifencei_zicntr_zihpm_zicbom_zicbop_zicboz_zimop_zcb_zcmop_zawrs_zfa_zfhmin_zba_zbb_zbs_zicond_smcntrpmf_smmpm_smnpm_sscofpmf_ssnpm_sstc_svade_svinval_svnapot_svpbmt"
#define TESSARA_RV64_HPM 8     // event counters, from mhpmcounter3 on: the default, see tessara_rv64_counters
#define TESSARA_RV64_EVT 127   // mhpmevent: the bits that choose the event

// A program counter has 40 bits.  A target that is not a valid Sv39 address becomes another one that is not valid (lv_exu.sv).
static inline reg_t tessara_rv64_pc(reg_t a) {
  const reg_t hi = a >> 39, s = (a >> 38) & 1;
  if (hi == (s ? (reg_t(1) << 25) - 1 : 0) || hi == 0) return a;
  return (s ? 0 : ~reg_t(0) << 39) | (a & ((reg_t(1) << 39) - 1));
}

// A register that keeps only some of its bits
struct tessara_rv64_masked : csr_t {
  csr_t_p r; reg_t keep;
  tessara_rv64_masked(processor_t* p, reg_t a, csr_t_p r, reg_t k) : csr_t(p, a), r(r), keep(k) {}
  void verify_permissions(insn_t i, bool w) const override { r->verify_permissions(i, w); }
  reg_t read() const noexcept override { return r->read(); }
  bool unlogged_write(const reg_t v) noexcept override { r->write(v & keep); return true; }
};

// What a trap writes to xepc: the program counter as above
struct tessara_rv64_epc : csr_t {
  csr_t_p r;
  tessara_rv64_epc(processor_t* p, reg_t a, csr_t_p r) : csr_t(p, a), r(r) {}
  reg_t read() const noexcept override { return r->read(); }
  bool unlogged_write(const reg_t v) noexcept override { r->write(tessara_rv64_pc(v)); return true; }
};

// and to xtval, when the fault is that of a fetch.  A data address is the one after the pointer masking.  Spike does the same, except for
// an sc outside of the memory.  A trap writes xtval before it changes the mode, so the masking is still that of the instruction, and
// doing it twice is the same as once
struct tessara_rv64_tval : csr_t {
  csr_t_p r, cause;
  tessara_rv64_tval(processor_t* p, reg_t a, csr_t_p r, csr_t_p cause) : csr_t(p, a), r(r), cause(cause) {}
  reg_t read() const noexcept override { return r->read(); }
  bool unlogged_write(const reg_t v) noexcept override {
    const reg_t c = cause->read();
    const bool data = c == CAUSE_MISALIGNED_LOAD || c == CAUSE_LOAD_ACCESS || c == CAUSE_MISALIGNED_STORE || c == CAUSE_STORE_ACCESS
                      || c == CAUSE_LOAD_PAGE_FAULT || c == CAUSE_STORE_PAGE_FAULT;
    r->write(c == CAUSE_FETCH_ACCESS || c == CAUSE_FETCH_PAGE_FAULT ? tessara_rv64_pc(v)
             : data ? proc->get_mmu()->generate_access_info(v, LOAD, {}).transformed_vaddr : v);
    return true;
  }
};

// wrs.nto ends at once, so it never reaches the time limit of mstatus.TW.  In Spike this limit is zero: it traps
static inline reg_t tessara_rv64_wrs(processor_t*, insn_t, reg_t pc) { return pc + 4; }

// cbo.zero faults with the address in rs1, after the pointer masking.  Spike writes single bytes from the beginning of the line, reports
// that address, and would also write to devices, where the core has an access fault
static inline reg_t tessara_rv64_cbz(processor_t* p, insn_t i, reg_t pc) {
  auto* s = p->get_state(); auto* m = p->get_mmu();
  if ((s->prv < PRV_M && !(s->menvcfg->read() & MENVCFG_CBZE)) || (s->prv == PRV_U && !(s->senvcfg->read() & SENVCFG_CBZE)))
    throw trap_illegal_instruction(i.bits());
  const auto x = m->generate_access_info(s->XPR[i.rs1()], STORE, {}); const reg_t a = x.transformed_vaddr;
  if (!m->sim->addr_to_mem(m->translate(x, 1))) throw trap_store_access_fault(s->v, a, 0, 0);
  for (int k = 0; k < 64; k += 8) m->store<uint64_t>((a & ~reg_t(63)) + k, 0);
  return pc + 4;
}

// n event counters.  Spike has event selectors, but its counters are zero.  Here they can be written, but do not count: the lockstep
// comparison takes their values from the core
static inline void tessara_rv64_counters(processor_t* p, int n) {
  auto* s = p->get_state();
  const reg_t run = (((reg_t(1) << n) - 1) << 3) | 5;
  s->csrmap[CSR_MCOUNTINHIBIT] = s->mcountinhibit = std::make_shared<masked_csr_t>(p, CSR_MCOUNTINHIBIT, run, 0);
  for (int i = 0; i < N_HPMCOUNTERS; i++) {
    const reg_t a = CSR_MHPMEVENT3 + i;
    s->mevent[i] = std::make_shared<masked_csr_t>(p, a, i < n ? MHPMEVENT_OF | MHPMEVENT_MINH | MHPMEVENT_SINH | MHPMEVENT_UINH | TESSARA_RV64_EVT : 0, 0);
    s->csrmap[a] = s->mevent[i];
    csr_t_p c;
    if (i < n) c = std::make_shared<basic_csr_t>(p, CSR_MHPMCOUNTER3 + i, 0); else c = std::make_shared<const_csr_t>(p, CSR_MHPMCOUNTER3 + i, 0);
    s->csrmap[CSR_MHPMCOUNTER3 + i] = c;
    s->csrmap[CSR_HPMCOUNTER3 + i] = std::make_shared<counter_proxy_csr_t>(p, CSR_HPMCOUNTER3 + i, c);
  }
}

static inline void tessara_rv64_choices(processor_t* p) {
  const insn_func_t w = tessara_rv64_wrs, z = tessara_rv64_cbz;
  p->register_custom_insn({MATCH_WRS_NTO, MASK_WRS_NTO, w, w, w, w, w, w, w, w});
  p->register_custom_insn({MATCH_CBO_ZERO, MASK_CBO_ZERO, z, z, z, z, z, z, z, z});
  p->build_opcode_map();
  auto* s = p->get_state();
  // senvcfg.FIOM and menvcfg.FIOM can be set: the specification demands it for a core with address translation, Spike has no such bits
  auto fiom = [&](csr_t_p c) { auto* m = dynamic_cast<masked_csr_t*>(c.get()); if (m) const_cast<reg_t&>(m->mask) |= 1; };
  fiom(s->senvcfg); fiom(s->menvcfg);
  // traps write these; csrw goes through csrmap and is not changed
  s->mepc = std::make_shared<tessara_rv64_epc>(p, CSR_MEPC, s->mepc);
  s->nonvirtual_sepc = std::make_shared<tessara_rv64_epc>(p, CSR_SEPC, s->nonvirtual_sepc);
  s->mtval = std::make_shared<tessara_rv64_tval>(p, CSR_MTVAL, s->mtval, s->mcause);
  s->nonvirtual_stval = std::make_shared<tessara_rv64_tval>(p, CSR_STVAL, s->nonvirtual_stval, s->nonvirtual_scause);
  auto fix  = [&](reg_t a, reg_t v) { s->csrmap[a] = std::make_shared<const_csr_t>(p, a, v); };
  auto keep = [&](reg_t a, reg_t m) { s->csrmap[a] = std::make_shared<tessara_rv64_masked>(p, a, s->csrmap.at(a), m); };
  fix(CSR_MISA, s->misa->read());                                // extensions cannot be switched off
  fix(CSR_MVENDORID, 0); fix(CSR_MARCHID, 0); fix(CSR_MIMPID, 0);
  tessara_rv64_counters(p, TESSARA_RV64_HPM);
  keep(CSR_MSECCFG, MSECCFG_PMM);                                // no Smepmp: Spike has its bits as soon as there is this register
  keep(CSR_MEDELEG, 0xB3FE);                                     // only causes that the core can raise: no misaligned fetch with C
  for (int i = 0; i < 16; i++) keep(CSR_PMPADDR0 + i, (1ull << 38) - 1);   // 40-bit physical addresses
}
