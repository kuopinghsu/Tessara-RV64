// CoreMark port: seeds, timer and the counters of the timed region
#include "coremark.h"
#ifndef ITERATIONS
#define ITERATIONS 10
#endif
#if VALIDATION_RUN
volatile ee_s32 seed1_volatile = 0x3415, seed2_volatile = 0x3415, seed3_volatile = 0x66;
#elif PERFORMANCE_RUN
volatile ee_s32 seed1_volatile = 0, seed2_volatile = 0, seed3_volatile = 0x66;
#elif PROFILE_RUN
volatile ee_s32 seed1_volatile = 8, seed2_volatile = 8, seed3_volatile = 8;
#endif
volatile ee_s32 seed4_volatile = ITERATIONS;
volatile ee_s32 seed5_volatile = 0;
ee_u32 default_num_contexts = 1;

#define csrr(r) ({ uint64_t v; asm volatile("fence; csrr %0," #r : "=r"(v)); v; })
static uint64_t c0, c1, i0, i1;
void start_time(void) { i0 = csrr(minstret); c0 = csrr(mcycle); }
void stop_time(void)  { c1 = csrr(mcycle); i1 = csrr(minstret); }
CORE_TICKS get_time(void) { return c1 - c0; }
// nominal 1 MHz; the check for 10 seconds of run time is not meaningful in simulation
secs_ret time_in_secs(CORE_TICKS t) { return (secs_ret)(t / 1000000); }

void portable_init(core_portable *p, int *argc, char *argv[]) {
  (void)argc; (void)argv;
  _Static_assert(sizeof(ee_ptr_int) == sizeof(void *) && sizeof(ee_u32) == 4, "types");
  p->portable_id = 1;
}
void portable_fini(core_portable *p) {
  p->portable_id = 0;
  printf("TIMED cycles %lu instret %lu\n", c1 - c0, i1 - i0);
}
