// Runtime of the bare-metal benchmarks: UART printf, string functions and the
// region counters.  setStats(1)/setStats(0) are called by the benchmark around
// the measured kernel.
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#define csrr(r) ({ uint64_t v; asm volatile("csrr %0," #r : "=r"(v)); v; })
volatile uint64_t tohost __attribute__((section(".tohost")));
volatile uint64_t fromhost __attribute__((section(".tohost")));
static volatile uint8_t *const uart = (uint8_t *)0x10000000;
static uint64_t c0, i0, cycles, instret;

int putchar(int c) { while (!(uart[5] & 0x20)) ; uart[0] = c; return c; }
void printstr(const char *s) { while (*s) putchar(*s++); }
static void num(unsigned long v, unsigned base, int width, int pad, int neg) {
  char b[24]; int n = 0;
  do { b[n++] = "0123456789abcdef"[v % base]; v /= base; } while (v);
  if (neg) b[n++] = '-';
  while (n < width) { putchar(pad); width--; }
  while (n) putchar(b[--n]);
}
static void vpr(const char *f, va_list ap) {
  for (; *f; f++) {
    if (*f != '%') { putchar(*f); continue; }
    int pad = ' ', w = 0, l = 0; f++;
    if (*f == '0') { pad = '0'; f++; }
    while (*f >= '0' && *f <= '9') w = w * 10 + *f++ - '0';
    while (*f == 'l') { l = 1; f++; }
    if (*f == 'd') { long v = l ? va_arg(ap, long) : va_arg(ap, int); num(v < 0 ? -v : v, 10, w, pad, v < 0); }
    else if (*f == 'u') num(l ? va_arg(ap, unsigned long) : va_arg(ap, unsigned), 10, w, pad, 0);
    else if (*f == 'x' || *f == 'p') num(l || *f == 'p' ? va_arg(ap, unsigned long) : va_arg(ap, unsigned), 16, w, pad, 0);
    else if (*f == 's') printstr(va_arg(ap, const char *));
    else if (*f == 'c') putchar(va_arg(ap, int));
    else putchar(*f);
  }
}
int printf(const char *f, ...) { va_list ap; va_start(ap, f); vpr(f, ap); va_end(ap); return 0; }

void setStats(int on) {
  asm volatile("fence");
  if (on) { i0 = csrr(minstret); c0 = csrr(mcycle); }
  else    { uint64_t c = csrr(mcycle), i = csrr(minstret); cycles += c - c0; instret += i - i0; }
}
void __attribute__((noreturn)) quit(int code) { tohost = ((uint64_t)code << 1) | 1; for (;;) ; }
void __attribute__((noreturn)) finish(int code) {
  if (cycles) printf("BENCH cycles %lu instret %lu\n", cycles, instret);
  printf(code ? "BENCH failed %d\n" : "BENCH ok\n", code);
  quit(code);
}
void __attribute__((noreturn)) bad_trap(uint64_t cause, uint64_t epc, uint64_t tval) {
  printf("unexpected trap: mcause %lx mepc %lx mtval %lx\n", cause, epc, tval); quit(99);
}

#ifndef RT_LIBC   // defined: they come from the C library of the compiler (Embench)
// string functions: word at a time, orc.b finds the terminator
#define ORCB(x) ({ uint64_t r; asm("orc.b %0,%1" : "=r"(r) : "r"(x)); r; })
#define ALIGNED(a, b) ((((uintptr_t)(a) | (uintptr_t)(b)) & 7) == 0)
typedef uint64_t __attribute__((may_alias)) W;
void *memcpy(void *d, const void *s, size_t n) {
  char *a = d; const char *b = s;
  if (ALIGNED(a, b)) for (; n >= 8; n -= 8, a += 8, b += 8) *(W *)a = *(const W *)b;
  while (n--) *a++ = *b++;
  return d;
}
void *memset(void *d, int c, size_t n) {
  char *a = d; uint64_t w = (uint8_t)c * 0x0101010101010101ull;
  while (n && ((uintptr_t)a & 7)) { *a++ = c; n--; }
  for (; n >= 8; n -= 8, a += 8) *(W *)a = w;
  while (n--) *a++ = c;
  return d;
}
size_t strlen(const char *s) { const char *p = s; while (*p) p++; return p - s; }
int strcmp(const char *a, const char *b) {
  if (ALIGNED(a, b))
    for (;; a += 8, b += 8) { uint64_t x = *(const W *)a, y = *(const W *)b; if (x != y || ORCB(x) != ~0ull) break; }
  while (*a && *a == *b) a++, b++;
  return *(unsigned char *)a - *(unsigned char *)b;
}
char *strcpy(char *d, const char *s) {
  char *a = d;
  if (ALIGNED(a, s)) for (; ORCB(*(const W *)s) == ~0ull; a += 8, s += 8) *(W *)a = *(const W *)s;
  while ((*a++ = *s++)) ;
  return d;
}
#endif
// entry used by the benchmarks written for several harts
void __attribute__((noreturn)) exit(int code) { finish(code); }
void __attribute__((weak)) thread_entry(int cid, int nc) { (void)cid; (void)nc; }
int __attribute__((weak)) main(void) { thread_entry(0, 1); return 0; }
