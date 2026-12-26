// How many taken branches the branch target buffer holds, and how many stores that miss the store queue and the store buffer
// take together.  Each of these stores is alone in its cache line and needs an entry of its own.
#include <stdint.h>
#include <stdio.h>
#define csr() ({ uint64_t v; asm volatile("csrr %0,mcycle" : "=r"(v)); v; })
#define cyc() ({ asm volatile("fence"); csr(); })
static void show(const char *what, int n, const char *unit, uint64_t t, uint64_t k) {
  printf("  %s %4d %s %d.%02d\n", what, n, unit, (int)(t / k), (int)(t * 100 / k % 100));
}
// n conditional branches, one every 8 bytes, all taken to the next one: 4096 of them just fill the instruction cache
#define CHAIN(n)                                                                                    \
  static void __attribute__((noinline, aligned(4096))) chain##n(void) {                             \
    asm volatile(".balign 64\n.option push\n.option norvc\n.rept " #n "\nbeq a0,a0,1f\nnop\n1:\n.endr\n.option pop"); \
  }
CHAIN(128) CHAIN(256) CHAIN(512) CHAIN(1024) CHAIN(2048) CHAIN(4096)
#define RUN(n) do {                                                                                 \
    for (int i = 0; i < 6; i++) chain##n();              /* learn */                                \
    uint64_t t = cyc(); for (int i = 0; i < 4; i++) chain##n();                                     \
    show("taken branches:", n, "in a loop, cycles per branch", cyc() - t, 4 * n);                   \
  } while (0)
static uint64_t mem[256 * 1024] __attribute__((aligned(4096)));
// n stores to lines that are not in the cache, 10 other instructions after each; time until all are committed
static uint64_t burst(int n, int round) {
  volatile uint64_t *p = mem + round * 8 * 64 * 5;
  uint64_t a = 1, t = cyc();
  for (int i = 0; i < n; i++) {
    p[8 * i] = a;
    asm volatile("addi %0,%0,1;xori %0,%0,3;addi %0,%0,1;xori %0,%0,3;addi %0,%0,1;xori %0,%0,3;addi %0,%0,1;xori %0,%0,3" : "+r"(a));
  }
  return csr() - t;
}
int main(void) {
  RUN(128); RUN(256); RUN(512); RUN(1024); RUN(2048); RUN(4096);
  for (int i = 0; i < 256 * 1024; i += 512) mem[i] = 0;          // address translation is off, this only warms up the memory model
  int round = 0;
  for (int n = 4; n <= 64; n *= 2) {
    uint64_t t = 0;
    burst(n, round++);
    for (int k = 0; k < 8; k++) t += burst(n, round++);
    show("burst of", n, "stores that miss, cycles per store", t, 8 * n);
  }
  return 0;
}
