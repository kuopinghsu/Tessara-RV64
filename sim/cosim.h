// Lockstep reference model (Spike)
#pragma once
#include <cstdint>
#include <cstddef>
#include <string>
struct Commit { uint64_t pc, wd; uint32_t inst; bool rdv, fp, rvc; uint8_t rd; };
struct Cosim {
  virtual ~Cosim() {}
  virtual uint8_t* mem() = 0;                       // private copy of main memory
  virtual void     start(uint64_t pc) = 0;
  virtual void     pmp(unsigned entries) = 0;       // PMP entries of the core that can be written
  virtual void     mmio(uint64_t pa, uint64_t v) = 0; // value returned to the DUT by an uncached load
  virtual bool     commit(const Commit&) = 0;       // false: mismatch (already reported)
  virtual bool     trap(bool intr, unsigned cause, uint64_t epc) = 0;
  virtual void     report() = 0;
};
Cosim* make_cosim(uint64_t base, uint64_t size);
