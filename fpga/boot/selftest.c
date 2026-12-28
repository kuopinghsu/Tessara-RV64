// Self test of the FPGA system, a program for the DDR4: time, all interrupts, floating point, atomic instructions, and the
// memory with more data than the cache holds.  Ends with the test finisher: LED V3 lights up, or blinks after an error.
#include "soc.h"
#ifndef KB
#define KB 1024            // memory to test
#endif
static volatile uint64_t seen;          // interrupts taken, by their number
static volatile uint32_t claimed;
static uint64_t mem[KB * 128] __attribute__((aligned(64)));

void trap(uint64_t cause, uint64_t epc, uint64_t tval) {
  if ((int64_t)cause >= 0) {
    print("trap: mcause "); print_hex(cause, 16); print(" mepc "); print_hex(epc, 16); print(" mtval "); print_hex(tval, 16); print("\n");
    FINISH = 0x3333;
    for (;;) ;
  }
  cause &= 63;
  seen |= 1ul << cause;
  if (cause == 3) MSIP = 0;
  if (cause == 7) MTIMECMP = ~0ul;
  if (cause == 11) { claimed = PLIC_CLAIM; UART(1) = 0; PLIC_CLAIM = claimed; }
}
static int errors;
static void check(const char *name, int ok) { print(name); print(ok ? ": ok\n" : ": FAILED\n"); errors += !ok; }
static int wait(int n) { for (int i = 0; i < 100000; i++) if (seen >> n & 1) return 1; return 0; }

int main(void) {
  print("self test from "); print_hex((uint64_t)main, 8); print(", misa "); print_hex(csr_read(misa), 16); print("\n");
  uint64_t c = csr_read(mcycle), t = MTIME;
  while (MTIME - t < 100) ;
  c = csr_read(mcycle) - c;
  uint64_t want = 10ul * CLK_MHZ;                                         // cycles in 10 us
  check("time", c > want - want / 5 && c < want + want / 5);

  csr_write(mie, 1 << 3 | 1 << 7 | 1 << 11);
  csr_set(mstatus, 8);
  MSIP = 1;
  check("software interrupt", wait(3));
  MTIMECMP = MTIME + 20;
  check("timer interrupt", wait(7));
  while (!(UART(5) & 0x40)) ;
  PLIC_PRIO(10) = 1; PLIC_THR = 0; PLIC_EN = 1 << 10; UART(1) = 2;        // the empty transmitter asks for an interrupt
  int ext = wait(11);
  check("UART interrupt", ext && claimed == 10 && PLIC_CLAIM == 0);
  csr_clear(mstatus, 8);

  volatile double x = 1.5, y = 2.25;
  volatile float f = 3.0f;
  double r;
  asm volatile("fsqrt.d %0, %1" : "=f"(r) : "f"(x * 1.5));
  check("floating point", x * y + 0.625 == 4.0 && f / 4.0f == 0.75f && r == 1.5);
  volatile uint64_t a = 40;
  uint64_t o = __atomic_fetch_add(&a, 2, __ATOMIC_SEQ_CST);
  check("atomic", o == 40 && a == 42);

  uint64_t n = KB * 128, v = 1, bad = 0;
  for (uint64_t i = 0; i < n; i++) { v = v * 6364136223846793005ul + 1442695040888963407ul; mem[i] = v; }
  v = 1; c = csr_read(mcycle);
  for (uint64_t i = 0; i < n; i++) { v = v * 6364136223846793005ul + 1442695040888963407ul; bad += mem[i] != v; }
  c = csr_read(mcycle) - c;
  for (uint64_t i = 0; i < n; i += 8) ((volatile uint8_t *)mem)[i * 8 + i / 8 % 64] ^= 0x5a;      // one byte in each line
  v = 1;
  for (uint64_t i = 0; i < n; i++) {
    v = v * 6364136223846793005ul + 1442695040888963407ul;
    uint64_t b = i / 8 % 64, w = (i % 8 == b / 8) ? v ^ 0x5aul << (b % 8 * 8) : v;
    bad += mem[i] != w;
  }
  check("memory", !bad);
  print("read "); print_dec(KB); print(" KiB in "); print_dec(c); print(" cycles, "); print_dec(KB * 1024ul * CLK_MHZ / c); print(" MB/s\n");
  print(errors ? "self test FAILED\n" : "self test passed\n");
  while (!(UART(5) & 0x40)) ;
  FINISH = errors ? 0x3333 : 0x5555;
  return 0;
}
