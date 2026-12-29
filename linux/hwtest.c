/* extensions of RVB23 below Linux, in user mode: cbo.zero, Zfa and Zfhmin, misaligned loads and stores (Zicclsm), a mapping with pages of
   64 KiB (Svnapot), pointer masking (Supm) if the kernel has it, event counters with perf_event_open, and samples that begin with the
   overflow of a counter (Sscofpmf) */
#include <errno.h>
#include <linux/perf_event.h>
#include <setjmp.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#include <unistd.h>
#if __has_include(<asm/hwprobe.h>)
#include <asm/hwprobe.h>
#endif

static int bad;
static void check(const char *what, int ok) { printf("hwtest: %s %s\n", what, ok ? "ok" : "MISMATCH"); bad |= !ok; }

static int counter(uint32_t type, uint64_t config, uint64_t period) {
  struct perf_event_attr a;
  memset(&a, 0, sizeof a);
  a.type = type; a.size = sizeof a; a.config = config; a.disabled = 1; a.exclude_kernel = 1; a.exclude_hv = 1;
  if (period) { a.sample_period = period; a.sample_type = PERF_SAMPLE_IP; a.wakeup_events = 1; }
  return syscall(SYS_perf_event_open, &a, 0, -1, -1, 0);
}
static uint64_t value(int fd) { uint64_t v = 0; return read(fd, &v, 8) == 8 ? v : ~0ull; }

/* 6 instructions, among them a load, a store and a branch, in each pass */
static __attribute__((noinline)) uint64_t loop(uint64_t *p, long n) {
  uint64_t s = 0, t;
  asm volatile("1: ld %1, 0(%2)\n add %0, %0, %1\n addi %3, %3, -1\n sd %1, 8(%2)\n nop\n bnez %3, 1b" : "+&r"(s), "=&r"(t), "+&r"(p), "+&r"(n) :: "memory");
  return s;
}
/* one load in every page of 4 KiB, again and again */
static uint64_t walk(char *p, size_t size, int rounds) {
  uint64_t s = 0;
  for (int r = 0; r < rounds; r++) for (size_t i = 0; i < size; i += 4096) s += *(volatile uint64_t *)(p + i + (r & 7) * 64);
  return s;
}

/* misaligned loads and stores trap, and the firmware does them.  All offsets around the end of a page, so they also cross lines and pages.
   Not flh and fsh: OpenSBI does not know them there and would stop the system, see "Limits" in docs/architecture.md */
#define LOAD(op, type) { type t; for (unsigned k = 0; k < sizeof t; k++) ((unsigned char *)&t)[k] = p[k]; \
  uint64_t x; asm volatile(#op " %0, 0(%1)" : "=r"(x) : "r"(p) : "memory"); ok &= x == (uint64_t)t; }
#define FLOAD(op, type) { type t; asm volatile(#op " %0, 0(%1)" : "=f"(t) : "r"(p) : "memory"); ok &= !memcmp(&t, p, sizeof t); }
#define STORE(op, reg, x) { memset(p - 8, 0x5a, 24); asm volatile(#op " %1, 0(%0)" ::"r"(p), reg(x) : "memory"); \
  for (int k = -8; k < 16; k++) ok &= p[k] == (k >= 0 && k < (int)sizeof x ? ((unsigned char *)&x)[k] : 0x5a); }
static int misaligned(void) {
  static _Alignas(4096) unsigned char m[8192];
  int ok = 1;
  for (int o = 4096 - 9; o <= 4096 + 8; o++) {
    unsigned char *p = m + o;
    for (int k = -8; k < 16; k++) p[k] = 37 * k + 11 * o;
    LOAD(lh, int16_t) LOAD(lhu, uint16_t) LOAD(lw, int32_t) LOAD(lwu, uint32_t) LOAD(ld, int64_t) FLOAD(flw, float) FLOAD(fld, double)
    uint64_t v = 0x8193a5b7c9dbedffu ^ (uint64_t)o * 0x01010101; uint32_t w = v; uint16_t h = v; double d; float f;
    memcpy(&d, &v, 8); memcpy(&f, &w, 4);
    STORE(sh, "r", h) STORE(sw, "r", w) STORE(sd, "r", v) STORE(fsw, "f", f) STORE(fsd, "f", d)
  }
  return ok;
}

/* pointers with tags (Supm): from version 6.13 on Linux lets a program choose how many upper bits of its pointers do not count: 0, 7 or 16.
   An access with a tag in other bits faults, and the signal reports the address without the bits that do not count.  System calls take
   pointers with tags as well */
#ifndef PR_SET_TAGGED_ADDR_CTRL
#define PR_SET_TAGGED_ADDR_CTRL 55
#define PR_GET_TAGGED_ADDR_CTRL 56
#define PR_TAGGED_ADDR_ENABLE 1
#endif
#ifndef PR_PMLEN_SHIFT
#define PR_PMLEN_SHIFT 24
#endif
static sigjmp_buf back;
static volatile uintptr_t fault;
static void segv(int sig, siginfo_t *i, void *c) { (void)sig; (void)c; fault = (uintptr_t)i->si_addr; siglongjmp(back, 1); }
static __attribute__((noinline)) int faults(volatile uint64_t *p) { if (sigsetjmp(back, 1)) return 1; *p += 0x100; return 0; }
static int masking(void) {
  static const uint16_t tags[] = {0, 0x8000, 0x0200, 0xfe00, 0x0100, 0x0001, 0x01ff, 0xffff, 0x5a5a};      /* bits 63 to 48 */
  static volatile uint64_t x[2];
  struct sigaction sa = {.sa_sigaction = segv, .sa_flags = SA_SIGINFO}, old;
  int ok = 1, fd[2];
  if (pipe(fd) || sigaction(SIGSEGV, &sa, &old)) return 0;
  for (int n = 0; n <= 16; n += n ? 9 : 7) {
    long mode = (long)n << PR_PMLEN_SHIFT | (n ? PR_TAGGED_ADDR_ENABLE : 0);
    ok &= !prctl(PR_SET_TAGGED_ADDR_CTRL, mode, 0, 0, 0) && prctl(PR_GET_TAGGED_ADDR_CTRL, 0, 0, 0, 0) == mode;
    for (unsigned k = 0; k < sizeof tags / sizeof *tags; k++) {
      uintptr_t a = (uintptr_t)x ^ (uintptr_t)tags[k] << 48, m = (uintptr_t)((intptr_t)(a << n) >> n);
      x[0] = k; x[1] = 0;
      if (faults((uint64_t *)a)) { ok &= m != (uintptr_t)x && fault == m && x[0] == k; continue; }
      ok &= m == (uintptr_t)x && x[0] == k + 0x100;
      ok &= write(fd[1], (void *)a, 8) == 8 && read(fd[0], (void *)(a + 8), 8) == 8 && x[1] == k + 0x100;
    }
  }
  prctl(PR_SET_TAGGED_ADDR_CTRL, 0, 0, 0, 0);
  sigaction(SIGSEGV, &old, 0); close(fd[0]); close(fd[1]);
  return ok;
}

int main(void) {
  /* cbo.zero, fli, fround, fcvtmod.w.d */
  static _Alignas(64) char line[192];
  memset(line, 0x5a, sizeof line);
  asm volatile("cbo.zero (%0)" ::"r"(line + 64 + 13) : "memory");
  int z = 1;
  for (int i = 0; i < 192; i++) z &= line[i] == (i / 64 == 1 ? 0 : 0x5a);
  check("cbo.zero", z);
  double a, b = -2.5, c = 4294967301.7; long w;
  asm volatile("fli.d %0, 0.625\n fround.d %1, %1, rne\n fcvtmod.w.d %2, %3, rtz" : "=&f"(a), "+&f"(b), "=r"(w) : "f"(c));
  check("Zfa", a == 0.625 && b == -2.0 && w == 5);
  /* flh, fsh, moves and conversions of half precision: -1.5, and twice as much to the place behind it */
  static uint16_t half[2] = {0xbe00, 0};
  float hs; double hd, ht; long hx;
  asm volatile("flh %2, 0(%4)\n fmv.x.h %3, %2\n fcvt.s.h %0, %2\n fcvt.h.s %0, %0\n fcvt.d.h %1, %0\n fadd.d %2, %1, %1\n fcvt.h.d %2, %2\n"
               "fsh %2, 2(%4)\n fmv.h.x %0, %3\n fcvt.s.h %0, %0" : "=&f"(hs), "=&f"(hd), "=&f"(ht), "=&r"(hx) : "r"(half) : "memory");
  check("Zfhmin", hs == -1.5f && hd == -1.5 && hx == (int16_t)0xbe00 && half[1] == 0xc200);
#if defined(RISCV_HWPROBE_EXT_ZFHMIN) && defined(SYS_riscv_hwprobe)
  struct riscv_hwprobe hw = {RISCV_HWPROBE_KEY_IMA_EXT_0, 0};
  check("hwprobe with Zfhmin", !syscall(SYS_riscv_hwprobe, &hw, 1, 0, 0, 0) && hw.value & RISCV_HWPROBE_EXT_ZFHMIN);
#endif
  check("misaligned loads and stores", misaligned());

  /* the same loads in pages of 64 KiB and of 4 KiB: how many page walks? */
  const size_t size = 1 << 20;
  uint64_t walks[2] = {0, 0};
  int fd = counter(PERF_TYPE_RAW, 72, 0);                             /* page walks for loads and stores */
  for (int k = 0; k < 2; k++) {
    char *p = mmap(0, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | (k ? 0 : MAP_HUGETLB | 16 << MAP_HUGE_SHIFT), -1, 0);
    if (p == MAP_FAILED) { printf("hwtest: mmap: %s\n", strerror(errno)); bad = 1; continue; }
    int ok = 1;
    for (size_t i = 0; i < size; i += 4096) *(uint64_t *)(p + i) = i ^ (uintptr_t)p;
    for (size_t i = 0; i < size; i += 4096) ok &= *(volatile uint64_t *)(p + i) == (i ^ (uintptr_t)p) && p[i + 100] == 0;
    check(k ? "pages of 4 KiB" : "pages of 64 KiB", ok);
    if (fd >= 0) { ioctl(fd, PERF_EVENT_IOC_RESET, 0); ioctl(fd, PERF_EVENT_IOC_ENABLE, 0); }
    walk(p, size, 20);
    if (fd >= 0) { ioctl(fd, PERF_EVENT_IOC_DISABLE, 0); walks[k] = value(fd); }
    munmap(p, size);
  }
  printf("hwtest: 5120 loads in 1 MiB: %lu page walks with pages of 64 KiB, %lu with 4 KiB\n", walks[0], walks[1]);

  if (prctl(PR_GET_TAGGED_ADDR_CTRL, 0, 0, 0, 0) >= 0) check("pointers with tags", masking());
  else printf("hwtest: pointers with tags: not in this kernel\n");

  /* event counters.  With a filter for the mode, cycles and instructions need one of the counters for events, too, and there may be only four
     of these: three events at a time */
  static uint64_t x[8] = {1};
  static const struct { const char *name; uint32_t type; uint64_t config; } ev[] = {
      {"cycles", PERF_TYPE_HARDWARE, PERF_COUNT_HW_CPU_CYCLES}, {"instructions", PERF_TYPE_HARDWARE, PERF_COUNT_HW_INSTRUCTIONS},
      {"branches", PERF_TYPE_HARDWARE, PERF_COUNT_HW_BRANCH_INSTRUCTIONS}, {"branch misses", PERF_TYPE_HARDWARE, PERF_COUNT_HW_BRANCH_MISSES},
      {"loads", PERF_TYPE_HW_CACHE, PERF_COUNT_HW_CACHE_L1D}, {"stores (raw event 9)", PERF_TYPE_RAW, 9}};
  int f[6]; uint64_t v[6], s = 0;
  for (int k = 0; k < 6; k += 3) {
    for (int i = k; i < k + 3; i++) f[i] = counter(ev[i].type, ev[i].config, 0);
    for (int i = k; i < k + 3; i++) ioctl(f[i], PERF_EVENT_IOC_ENABLE, 0);
    s += loop(x, 100000);
    for (int i = k; i < k + 3; i++) ioctl(f[i], PERF_EVENT_IOC_DISABLE, 0);
    for (int i = k; i < k + 3; i++) { v[i] = value(f[i]); close(f[i]); printf("hwtest: %lu %s\n", v[i], ev[i].name); }
  }
  check("counters", s == 200000 && v[0] != ~0ull && v[0] > 100000 && v[1] >= 600000 && v[1] < 620000 && v[2] >= 100000 && v[2] < 120000
        && v[3] < 10000 && v[4] >= 100000 && v[4] < 110000 && v[5] >= 100000 && v[5] < 110000);

  /* samples: the kernel writes one for every overflow */
  int g = counter(PERF_TYPE_HARDWARE, PERF_COUNT_HW_INSTRUCTIONS, 50000);
  struct perf_event_mmap_page *m = mmap(0, 3 * 4096, PROT_READ | PROT_WRITE, MAP_SHARED, g, 0);
  int n = 0, in = 0;
  if (g >= 0 && m != MAP_FAILED) {
    ioctl(g, PERF_EVENT_IOC_ENABLE, 0);
    loop(x, 100000);
    ioctl(g, PERF_EVENT_IOC_DISABLE, 0);
    char *d = (char *)m + 4096;
    for (uint64_t t = m->data_tail; t < m->data_head;) {
      struct perf_event_header *h = (void *)(d + t % 8192);
      if (h->type == PERF_RECORD_SAMPLE) { uint64_t ip = *(uint64_t *)(h + 1); n++; in += ip >= (uint64_t)loop && ip < (uint64_t)loop + 64; }
      t += h->size;
    }
  } else printf("hwtest: no samples: %s\n", strerror(errno));
  printf("hwtest: %d samples, %d of them in the loop\n", n, in);
  check("samples", n >= 11 && n <= 13 && in >= n - 1);
  return bad;
}
