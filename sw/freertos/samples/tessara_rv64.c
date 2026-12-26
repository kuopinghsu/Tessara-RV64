// What the general samples do not touch: floating-point registers across preemption, an external interrupt through the
// PLIC that wakes a task, and a task that runs in user mode inside the physical memory that PMP grants it.
#include <stdint.h>
#include <stdio.h>
#include "FreeRTOS.h"
#include "task.h"
#include "semphr.h"
#include "kv_platform.h"

#define NFP    3
#define TICKS  12
#define PAGE   __attribute__((aligned(4096)))
#define csrw(r, v) asm volatile("csrw " #r ", %0" :: "r"((uint64_t)(v)))
#define csrr(r) ({ uint64_t v_; asm volatile("csrr %0, " #r : "=r"(v_)); v_; })

extern uint64_t fp_hold(uint64_t seed, uint64_t n);
extern void user_call(void (*fn)(void *), void *arg, void *sp);
extern void user_exit(void), user_back(void);
extern uint64_t user_ld(volatile void *a);
extern void user_sd(volatile void *a, uint64_t v);
extern void user_jump(volatile void *a);
extern char __text_start[], __text_end[];
extern void *volatile pxCurrentTCB;

static int bad;
static void check(int ok, const char *what) { printf("  %-58s %s\n", what, ok ? "ok" : "FAILED"); if (!ok) bad++; }

// ---- floating point: tasks of equal priority, switched by the tick in the middle of their loops
static volatile uint64_t fp_err[NFP], fp_loops[NFP];
static SemaphoreHandle_t fp_done;
static void fp_task(void *p) {
  uint64_t k = (uint64_t)p, seed = 0x4009123456789000ull * (2 * k + 1) + 37 * k;
  TickType_t end = xTaskGetTickCount() + TICKS;
  while (xTaskGetTickCount() < end) { fp_err[k] += fp_hold(seed, 20); fp_loops[k]++; }
  xSemaphoreGive(fp_done);
  vTaskDelete(NULL);
}

// ---- external interrupt: the UART asks for the next character, the handler wakes the task that sends it
static volatile uint8_t *const uart = (uint8_t *)0x10000000;
#define PLIC(o) (*(volatile uint32_t *)(0x0c000000ul + (o)))
#define UART_IRQ 10
static SemaphoreHandle_t tx_ready;
static volatile unsigned n_irq, n_other;
void freertos_risc_v_application_interrupt_handler(uint64_t cause) {
  BaseType_t woken = pdFALSE;
  if (cause != (1ull << 63 | 11)) { n_other++; return; }
  uint32_t id = PLIC(0x200004);
  if (id == UART_IRQ) { if ((uart[2] & 15) == 2) { n_irq++; xSemaphoreGiveFromISR(tx_ready, &woken); } else n_other++; }
  else if (id) n_other++;
  if (id) PLIC(0x200004) = id;
  portYIELD_FROM_ISR(woken);
}
static unsigned irq_send(const char *s) {
  unsigned n = 0;
  PLIC(4 * UART_IRQ) = 1; PLIC(0x200000) = 0; PLIC(0x2000) = 1u << UART_IRQ;
  uart[1] = 2;                                      // the transmitter is empty: the first interrupt comes at once
  for (; *s; s++, n++) if (xSemaphoreTake(tx_ready, 10) != pdTRUE) break; else uart[0] = *s;
  xSemaphoreTake(tx_ready, 10);
  uart[1] = 0; PLIC(0x2000) = 0;
  return n;
}

// ---- user mode under PMP
struct user { volatile uint64_t *secret; volatile uint64_t got, steps, sum; };
static PAGE union { struct user u; uint8_t b[8192]; } upage;       // the only memory that user mode may write
static PAGE volatile uint64_t secret[512];                         // the kernel's
static volatile struct { uint64_t cause, epc, tval; } trap[8];
static volatile unsigned n_trap;
#define ADD 33                                      // additional context, see freertos_risc_v_chip_specific_extensions.h
void freertos_risc_v_application_exception_handler(uint64_t cause) {
  uint64_t *frame = *(uint64_t **)pxCurrentTCB;     // 0: where to continue, ADD + 1: ra, ADD + 30: mstatus
  if ((frame[ADD + 30] >> 11 & 3) != 0) { printf("exception %lu in M mode at %lx\n", cause, csrr(mepc)); kv_exit(99); }
  if (cause == 8) { frame[0] = (uint64_t)user_back; frame[ADD + 30] |= 3 << 11; return; }
  if (n_trap < 8) { trap[n_trap].cause = cause; trap[n_trap].epc = csrr(mepc); trap[n_trap].tval = csrr(mtval); }
  n_trap++;
  if (cause == 1) frame[0] = frame[ADD + 1];
}
static void user_main(void *p) {                    // U mode: may only use its argument, its stack and constants
  struct user *u = p;
  u->got = 0x55;
  uint64_t x = user_ld(u->secret);                  // refused: x keeps the address
  if (x != (uint64_t)u->secret) u->got = x;
  user_sd(u->secret, 0xbad);                        // refused
  user_sd(__text_start, 0xbad);                     // refused: code is read-only
  user_jump(u);                                     // refused: data is not executable
  uint64_t s = 1;
  for (uint64_t i = 0; i < 60000; i++) { s = s * 6364136223846793005ull + i; u->steps = i + 1; }
  u->sum = s;
  asm volatile("la t0, user_exit; jr t0" ::: "t0");
}
static volatile uint64_t other_runs, stop_other;
static void other_task(void *p) { (void)p; while (!stop_other) other_runs++; vTaskDelete(NULL); }
static void pmp_on(void) {
  csrw(pmpaddr0, (uint64_t)__text_start >> 2);
  csrw(pmpaddr1, (uint64_t)__text_end >> 2);
  csrw(pmpaddr2, ((uint64_t)&upage >> 2) | (sizeof upage / 8 - 1));
  csrw(pmpcfg0, 0x1b0d00);                          // 1: up to __text_end, read and execute; 2: user's pages, read and write
}

static void main_task(void *p) {
  (void)p;
  printf("floating point: %d tasks for %d ticks\n", NFP, TICKS);
  fp_done = xSemaphoreCreateCounting(NFP, 0);
  for (uint64_t k = 0; k < NFP; k++) xTaskCreate(fp_task, "fp", configMINIMAL_STACK_SIZE, (void *)k, 1, NULL);
  for (int k = 0; k < NFP; k++) xSemaphoreTake(fp_done, portMAX_DELAY);
  int ok = 1, ran = 1;
  for (int k = 0; k < NFP; k++) { ok &= fp_err[k] == 0; ran &= fp_loops[k] > 0; }
  check(ran, "every task ran");
  check(ok, "f0 to f31 and fcsr survive every switch");

  static const char msg[] = "  this line is sent by interrupts\n";
  printf("external interrupt: UART through the PLIC\n"); fflush(stdout);
  tx_ready = xSemaphoreCreateBinary();
  unsigned n = irq_send(msg);
  check(n == sizeof msg - 1 && n_irq == n + 1, "one interrupt for every character");
  check(n_other == 0, "no other interrupt");

  printf("user mode with PMP\n");
  secret[0] = 0x123456789abcdef0ull;
  upage.u.secret = secret;
  uint64_t code = *(uint64_t *)__text_start;
  xTaskCreate(other_task, "other", configMINIMAL_STACK_SIZE, NULL, uxTaskPriorityGet(NULL), NULL);
  pmp_on();
  TickType_t t0 = xTaskGetTickCount();
  user_call(user_main, &upage.u, upage.b + sizeof upage);
  TickType_t t1 = xTaskGetTickCount();
  stop_other = 1;
  uint64_t s = 1; for (uint64_t i = 0; i < 60000; i++) s = s * 6364136223846793005ull + i;
  check(n_trap == 4, "four accesses refused, nothing else");
  check(trap[0].cause == 5 && trap[0].tval == (uint64_t)secret && trap[0].epc == (uint64_t)user_ld, "load from the kernel's data: access fault");
  check(trap[1].cause == 7 && trap[1].tval == (uint64_t)secret && trap[1].epc == (uint64_t)user_sd, "store to the kernel's data: access fault");
  check(trap[2].cause == 7 && trap[2].tval == (uint64_t)__text_start && trap[2].epc == (uint64_t)user_sd, "store to code: access fault");
  check(trap[3].cause == 1 && trap[3].tval == (uint64_t)&upage && trap[3].epc == (uint64_t)&upage, "execution of data: access fault");
  check(upage.u.got == 0x55 && secret[0] == 0x123456789abcdef0ull && *(uint64_t *)__text_start == code, "nothing leaked, nothing changed");
  check(upage.u.steps == 60000 && upage.u.sum == s, "the user program computed the right result");
  check(t1 > t0 && other_runs > 0, "it was preempted by another task meanwhile");
  printf(bad ? "\n[FAIL] %d checks\n" : "\n[PASS] Tessara-RV64 test\n", bad);
  fflush(stdout);
  kv_exit(bad != 0);
}

int main(void) {
  printf("\nFreeRTOS %s on Tessara-RV64\n", tskKERNEL_VERSION_NUMBER);
  xTaskCreate(main_task, "main", configMINIMAL_STACK_SIZE * 4, NULL, 2, NULL);
  vTaskStartScheduler();
  return 1;
}
