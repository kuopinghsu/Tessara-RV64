// load-to-use latency, loads per cycle, store forwarding, dual-issue limit and memory bandwidth
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#define cyc() ({ uint64_t v; asm volatile("fence; csrr %0,mcycle" : "=r"(v)); v; })
static uint64_t ring[1 << 17] __attribute__((aligned(64)));
static double chase(unsigned bytes, unsigned stride) {
  unsigned n = bytes / 8, s = stride / 8;
  for (unsigned i = 0; i < n; i += s) ring[i] = (uint64_t)&ring[(i + s * 7) % n];
  uint64_t p = (uint64_t)ring; unsigned k = 4096;
  for (unsigned i = 0; i < n / s; i++) p = *(uint64_t *)p;
  uint64_t t = cyc();
  for (unsigned i = 0; i < k; i += 8)
    asm volatile("ld %0,0(%0);ld %0,0(%0);ld %0,0(%0);ld %0,0(%0);ld %0,0(%0);ld %0,0(%0);ld %0,0(%0);ld %0,0(%0)" : "+r"(p));
  t = cyc() - t;
  return (double)t / k;
}
// list search as in CoreMark: four loads and two branches for each element
struct node { struct node *next; short *info; };
static double list(void) {
  static struct node l[64] __attribute__((aligned(64))); static short d[64][2]; static uint64_t stk[1];
  for (int i = 0; i < 64; i++) { l[i].next = i < 63 ? &l[i + 1] : 0; l[i].info = d[i]; d[i][1] = i; }
  stk[0] = 77; uint64_t t = cyc(), x, y, z;
  for (int r = 0; r < 100; r++) {
    struct node *p = l;
    asm volatile("j 2f; 1: ld %0,0(%0); beqz %0,3f; 2: ld %1,8(%0); ld %3,0(%4); lh %2,2(%1); bne %2,%3,1b; 3:"
                 : "+r"(p), "=&r"(x), "=&r"(y), "=&r"(z) : "r"(stk), "m"(*stk));
  }
  return (double)(cyc() - t) / 6400;
}
static void show(const char *what, double v) { printf("  %s %d.%02d\n", what, (int)v, (int)(v * 100) % 100); }
int main(void) {
  show("load to use, L1 hit (cycles)      ", chase(4096, 64));
  show("load to use, memory (cycles)      ", chase(1 << 19, 64));
  uint64_t t, a = 1, b = 2, c = 3, d = 4; int n = 4000;
  t = cyc();
  for (int i = 0; i < n; i++) asm volatile("add %0,%0,%3;add %1,%1,%3;xor %2,%2,%3;addi %0,%0,1;addi %1,%1,1;xori %2,%2,1;"
      "add %0,%0,%3;add %1,%1,%3;xor %2,%2,%3;addi %0,%0,1;addi %1,%1,1;xori %2,%2,1" : "+r"(a), "+r"(b), "+r"(d) : "r"(c));
  show("integer ALU instructions per cycle", 14.0 * n / (cyc() - t));
  t = cyc();
  for (int i = 0; i < n; i++) asm volatile("ld t0,0(%0);ld t0,8(%0);ld t0,16(%0);ld t0,24(%0);ld t0,32(%0);ld t0,40(%0);ld t0,48(%0);ld t0,56(%0);"
      "ld t0,0(%0);ld t0,8(%0);ld t0,16(%0);ld t0,24(%0);ld t0,32(%0);ld t0,40(%0);ld t0,48(%0);ld t0,56(%0)" :: "r"(ring) : "t0");
  show("loads per cycle, L1 hits          ", 16.0 * n / (cyc() - t));
  show("list search (cycles per element)  ", list());
  t = cyc();
  for (int i = 0; i < n; i++) asm volatile("sd %0,0(%1); ld %0,0(%1)" : "+r"(a) : "r"(ring) : "memory");
  show("store to load forwarding (cycles) ", (double)(cyc() - t) / n);
  double x = 1.0, y = 1.0000001;
  t = cyc(); for (int i = 0; i < n; i++) asm volatile("fmadd.d %0,%0,%1,%1" : "+f"(x) : "f"(y));
  show("fmadd.d latency (cycles)          ", (double)(cyc() - t) / n);
  t = cyc(); for (int i = 0; i < n; i++) asm volatile("mul %0,%0,%1" : "+r"(a) : "r"(b));
  show("mul latency (cycles)              ", (double)(cyc() - t) / n);
  unsigned sz = 1 << 19;
  t = cyc(); for (unsigned i = 0; i < sz / 8; i += 8) asm volatile("ld t0,0(%0);ld t0,8(%0);ld t0,16(%0);ld t0,24(%0);ld t0,32(%0);ld t0,40(%0);ld t0,48(%0);ld t0,56(%0)" :: "r"(&ring[i]) : "t0");
  show("memory read (bytes/cycle)         ", (double)sz / (cyc() - t));
  t = cyc(); memset(ring, 0, sz); show("memory write (bytes/cycle)        ", (double)sz / (cyc() - t));
  t = cyc(); memcpy(ring, ring + sz / 8, sz); show("memcpy (bytes/cycle)              ", (double)sz / (cyc() - t));
  return 0;
}
