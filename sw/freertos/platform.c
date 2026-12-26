// Tessara-RV64 under FreeRTOS: console, end of the simulation, what newlib needs, and defaults for the hooks
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/stat.h>
#include "FreeRTOS.h"
#include "task.h"
#include "kv_platform.h"
#undef errno
extern int errno;

static volatile uint8_t *const uart = (uint8_t *)0x10000000;
static volatile uint32_t *const finisher = (uint32_t *)0x100000;

void kv_putc(char c) { while (!(uart[5] & 0x20)) ; uart[0] = c; }
void kv_exit(int code) { *finisher = code ? ((uint32_t)(code & 0xff) << 16) | 0x3333 : 0x5555; for (;;) ; }

static void say(const char *s) { while (*s) kv_putc(*s++); }
static void hex(uint64_t v) { for (int i = 60; i >= 0; i -= 4) kv_putc("0123456789abcdef"[(v >> i) & 15]); }
void rtos_assert(const char *file, int line) {
  taskDISABLE_INTERRUPTS();
  say("\nassertion failed: "); say(file); say(" line 0x"); hex(line); kv_putc('\n'); kv_exit(98);
}

// A program that expects exceptions or interrupts brings its own handlers
void __attribute__((weak)) freertos_risc_v_application_exception_handler(uint64_t cause) {
  uint64_t epc, tval;
  asm volatile("csrr %0, mepc" : "=r"(epc)); asm volatile("csrr %0, mtval" : "=r"(tval));
  say("\nunexpected exception "); hex(cause); say(" at "); hex(epc); say(" mtval "); hex(tval); kv_putc('\n'); kv_exit(99);
}
void __attribute__((weak)) freertos_risc_v_application_interrupt_handler(uint64_t cause) {
  say("\nunexpected interrupt "); hex(cause); kv_putc('\n'); kv_exit(97);
}
void __attribute__((weak)) vApplicationIdleHook(void) { asm volatile("wfi"); }
void __attribute__((weak)) vApplicationMallocFailedHook(void) { say("\nout of heap\n"); kv_exit(96); }
void __attribute__((weak)) vApplicationStackOverflowHook(TaskHandle_t t, char *name) {
  (void)t; say("\nstack overflow: "); say(name); kv_putc('\n'); kv_exit(95);
}

extern char __heap_start[], __heap_end[];
void *_sbrk(intptr_t n) {
  static char *p = __heap_start;
  if (p + n > __heap_end) { errno = ENOMEM; return (void *)-1; }
  p += n; return p - n;
}
void __malloc_lock(struct _reent *r) { (void)r; vTaskSuspendAll(); }
void __malloc_unlock(struct _reent *r) { (void)r; xTaskResumeAll(); }
int _write(int fd, const char *s, int n) {          // a line stays in one piece
  (void)fd; vTaskSuspendAll();
  for (int i = 0; i < n; i++) kv_putc(s[i]);
  xTaskResumeAll(); return n;
}
int _read(int fd, char *s, int n) { (void)fd; (void)s; (void)n; return 0; }
int _close(int fd) { (void)fd; return -1; }
int _lseek(int fd, int o, int w) { (void)fd; (void)o; (void)w; return 0; }
int _isatty(int fd) { (void)fd; return 1; }
int _fstat(int fd, struct stat *st) { (void)fd; st->st_mode = S_IFCHR; return 0; }
int _getpid(void) { return 1; }
int _kill(int p, int s) { (void)p; (void)s; errno = EINVAL; return -1; }
void _exit(int code) { kv_exit(code); }
