// Lockstep reference model (Spike)
#pragma once
#include <cstdint>
#include <cstddef>
#include <string>
#include <vector>
// Test device that copies memory behind the cache, like DMA without coherence.  Registers of 64 bits: source, destination, length
// in bytes (all multiples of 64); writing the length copies at once.  Reading the length gives the number of copies so far.
struct Dma {
  static const uint64_t ADDR = 0x10001000;
  uint64_t src = 0, dst = 0, len = 0, n = 0; bool go = false;
  static bool here(uint64_t a) { return a >= ADDR && a < ADDR + 24; }
  uint64_t read(uint64_t a) const { return a == ADDR ? src : a == ADDR + 8 ? dst : a == ADDR + 16 ? n : 0; }
  void write(uint64_t a, uint64_t d) { if (a == ADDR) src = d; else if (a == ADDR + 8) dst = d; else if (a == ADDR + 16) { len = d; go = true; n++; } }
  bool ok(uint64_t base, uint64_t size) const {
    uint64_t s = src - base, d = dst - base;
    return !((s | d | len) & 63) && s < size && d < size && len <= size - s && len <= size - d && (s >= d + len || d >= s + len);
  }
};
struct Commit { uint64_t pc, wd; uint32_t inst; bool rdv, fp, rvc; uint8_t rd; bool dbg; };
struct Cosim {
  virtual ~Cosim() {}
  virtual uint8_t* mem() = 0;                       // private copy of main memory
  virtual void     start(uint64_t pc) = 0;
  virtual void     pmp(unsigned entries) = 0;       // PMP entries of the core that can be written
  virtual void     hpm(unsigned counters) = 0;      // event counters of the core
  virtual bool     mmio(uint64_t pa, int sz, uint64_t v) = 0;        // uncached load of 1 << sz bytes, value returned to the DUT
  virtual bool     mmio_wr(uint64_t pa, int sz, uint64_t v) = 0;     // uncached store
  virtual bool     commit(const Commit&) = 0;       // false: mismatch (already reported)
  virtual bool     trap(bool intr, unsigned cause, uint64_t epc) = 0;
  virtual bool     debug(uint64_t dpc) = 0;         // debug mode is entered; until resume() commits are instructions of the debug module
  virtual bool     resume() = 0;
  virtual bool     xtval(uint64_t mtval, uint64_t stval) = 0;       // after a trap
  virtual bool     memory(const uint8_t* m, const std::vector<bool>& pg, uint64_t nst) = 0;   // at the end: memory after the nst stores that left the core, pages written
  virtual void     report() = 0;
};
Cosim* make_cosim(uint64_t base, uint64_t size);
std::string disassemble_rv64(uint32_t inst);
