// CoreMark-PRO on the bare core: what its abstraction layer (mith/al, compiled as it is) expects from an operating system.
// One context, no threads, no files.  The clock is mcycle at a nominal 1 GHz: 1 ns in the output of the harness is one core cycle.
#include <errno.h>
#include <malloc.h>
#include <stdint.h>
#include <sys/stat.h>
#include <time.h>
#define csrr(r) ({ uint64_t v; asm volatile("csrr %0," #r : "=r"(v)); v; })
// start code, program and stack have the first 4 MiB (crt.S), the heap has the rest of the memory
#define STACK_TOP 0x80400000ul
#define STACK_MIN 0x40000ul
#ifndef CMP_MEM
#define CMP_MEM 64      // MiB, as --mem of the simulator
#endif
#define HEAP_END  (0x80000000ul + CMP_MEM * 0x100000ul)
extern char _end[];
int putchar(int c);
int printf(const char *f, ...);
void quit(int code);
int workload_main(int argc, char **argv);

// the harness reads the clock right before the first and right after the last iteration: instructions of the same region
static uint64_t c0, i0, c1, i1;
int clock_gettime(clockid_t id, struct timespec *t) {
  asm volatile("fence");
  uint64_t c = csrr(mcycle), i = csrr(minstret);
  (void)id;
  if (!c0) c0 = c, i0 = i; else c1 = c, i1 = i;
  t->tv_sec = c / 1000000000; t->tv_nsec = c % 1000000000;
  return 0;
}

void *_sbrk(ptrdiff_t n) {
  static uintptr_t brk = STACK_TOP;
  if (brk + n > HEAP_END) { errno = ENOMEM; return (void *)-1; }
  void *p = (void *)brk; brk += n;
  return p;
}
int posix_memalign(void **p, size_t align, size_t n) { return (*p = memalign(align, n)) ? 0 : ENOMEM; }
int _write(int fd, const char *p, int n) { (void)fd; for (int i = 0; i < n; i++) putchar(p[i]); return n; }
int _read(int fd, char *p, int n) { (void)fd; (void)p; (void)n; return 0; }
int _isatty(int fd) { (void)fd; return 1; }             // stdout is written line by line
int _fstat(int fd, struct stat *s) { (void)fd; s->st_mode = S_IFCHR; return 0; }
int _lseek(int fd, int off, int from) { (void)fd; (void)off; (void)from; return 0; }
int _close(int fd) { (void)fd; return -1; }
int _open(const char *name, int flags, int mode) { (void)name; (void)flags; (void)mode; errno = ENOENT; return -1; }
int _getpid(void) { return 1; }
int _kill(int pid, int sig) { (void)pid; quit(sig); return 0; }

// CMP_ARGS: the command line of the workload, "-v0", "-i2", ...
int main(void) {
  static char *argv[] = {"workload", CMP_ARGS, 0};
  if ((uintptr_t)_end > STACK_TOP - STACK_MIN) { printf("the program reaches into the stack\n"); return 1; }
  int r = workload_main(sizeof argv / sizeof *argv - 1, argv);
  printf("TIMED cycles %lu instret %lu\n", c1 - c0, i1 - i0);
  return r;
}
