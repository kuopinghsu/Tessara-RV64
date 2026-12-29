// What the core gets from the memory: programs with more data than the D-cache holds.  They show the miss registers, the evict
// buffers and the prefetcher (LV_MSHR_N, LV_EV_N and LV_PS_DEG in rtl/lv_pkg.sv), sw/bench/latency.c the rest of the memory system.
// Bytes are the ones that the program loads and stores, as in STREAM; where it takes one word of a line, the whole line counts.
#include <stdint.h>
#include <stdio.h>
#define cyc() ({ uint64_t v; asm volatile("fence; csrr %0,mcycle" : "=r"(v)); v; })
#define N    65536L                       // bytes of each array, 2 times the D-cache of 4 issues
#define STEP (N + 4096 + 9 * 64)          // the arrays begin at different lines of a page
#define R    1024                         // lines in random order
static char mem[4 * STEP + 262144] __attribute__((aligned(4096)));
#define S(k) (mem + (k) * STEP)
static void show(const char *what, double v) { printf("  %s %d.%02d\n", what, (int)v, (int)(v * 100) % 100); }

static void __attribute__((noinline)) rd8(char *a, long n) {        // every word
  char *e = a + n;
  asm volatile("1: ld t0,0(%0);ld t0,8(%0);ld t0,16(%0);ld t0,24(%0);ld t0,32(%0);ld t0,40(%0);ld t0,48(%0);ld t0,56(%0);"
               "addi %0,%0,64;bltu %0,%1,1b" : "+r"(a) : "r"(e) : "t0", "memory");
}
static void __attribute__((noinline)) rd1(char *a, long n) {        // one word of each line
  char *e = a + n;
  asm volatile("1: ld t0,0(%0);ld t0,64(%0);ld t0,128(%0);ld t0,192(%0);addi %0,%0,256;bltu %0,%1,1b" : "+r"(a) : "r"(e) : "t0", "memory");
}
static void __attribute__((noinline)) wr8(char *a, long n) {
  char *e = a + n;
  asm volatile("1: sd zero,0(%0);sd zero,8(%0);sd zero,16(%0);sd zero,24(%0);sd zero,32(%0);sd zero,40(%0);sd zero,48(%0);sd zero,56(%0);"
               "addi %0,%0,64;bltu %0,%1,1b" : "+r"(a) : "r"(e) : "memory");
}
static void __attribute__((noinline)) copy(char *d, const char *s, long n) {
  char *e = d + n;
  asm volatile("1: ld t0,0(%1);ld t1,8(%1);ld t2,16(%1);ld t3,24(%1);ld t4,32(%1);ld t5,40(%1);ld t6,48(%1);ld a7,56(%1);"
               "sd t0,0(%0);sd t1,8(%0);sd t2,16(%0);sd t3,24(%0);sd t4,32(%0);sd t5,40(%0);sd t6,48(%0);sd a7,56(%0);"
               "addi %1,%1,64;addi %0,%0,64;bltu %0,%2,1b"
               : "+r"(d), "+r"(s) : "r"(e) : "t0", "t1", "t2", "t3", "t4", "t5", "t6", "a7", "memory");
}
static void __attribute__((noinline)) triad(double *restrict a, const double *restrict b, const double *restrict c, double s, long n) {
  for (long i = 0; i < n; i += 4) {
    a[i] = b[i] + s * c[i]; a[i + 1] = b[i + 1] + s * c[i + 1]; a[i + 2] = b[i + 2] + s * c[i + 2]; a[i + 3] = b[i + 3] + s * c[i + 3];
  }
}
// lines in random order: the addresses do not depend on the data, so the misses can overlap
static uint64_t __attribute__((noinline)) rnd(char *a, long n, uint64_t x, int w) {
  uint64_t s = 0;
  for (long i = 0; i < n; i++) {
    x = x * 6364136223846793005ull + 1105;
    uint64_t *p = (uint64_t *)(a + (x >> 30 & (262144 - 64)));
    if (w) *p += x; else s += *p;
  }
  return s;
}
// a list through all lines of 256 KiB in random order: each load needs the one before
static uint64_t ring(char *a) {
  uint64_t i = 0;
  for (int k = 0; k < 4096; k++) { uint64_t j = (i * 1229 + 1) & 4095; *(uint64_t *)(a + i * 64) = (uint64_t)(a + j * 64); i = j; }
  return (uint64_t)a;
}
static void __attribute__((noinline)) code(void) {                  // 64 KiB of code without a branch
  asm volatile(".option push;.option norvc;.rept 4096;add t0,t0,t1;xor t2,t2,t1;addi t0,t0,1;xori t2,t2,1;.endr;.option pop" ::: "t0", "t1", "t2");
}
volatile uint64_t sink;
#define T(what, bytes, op) do { uint64_t t = cyc(); op; t = cyc() - t; show(what, (double)(bytes) / t); } while (0)
int main(void) {
  char *b = mem + 4 * STEP;                                         // 256 KiB
  T("read, all of it (bytes/cycle)          ", N, rd8(S(0), N));
  T("read, one word a line (bytes/cycle)    ", N, rd1(S(1), N));
  T("read, random lines (bytes/cycle)       ", R * 64, sink = rnd(b, R, 12345, 0));
  T("write (bytes/cycle)                    ", N, wr8(S(2), N));
  T("copy (bytes/cycle)                     ", 2 * N, copy(S(3), S(0), N));
  T("triad a = b + s * c (bytes/cycle)      ", 3 * N, triad((double *)S(1), (double *)S(2), (double *)S(0), 1.5, N / 8));
  T("change random lines (bytes/cycle)      ", R * 64, rnd(b, R, 999, 1));
  uint64_t p = ring(b), t = cyc();
  for (int i = 0; i < 64; i++) asm volatile("ld %0,0(%0);ld %0,0(%0);ld %0,0(%0);ld %0,0(%0)" : "+r"(p));
  t = cyc() - t; sink = p;
  show("a list in random order, a line (cycles)", (double)t / 256);
  T("code without branches (bytes/cycle)    ", 65536, code());
  return 0;
}
