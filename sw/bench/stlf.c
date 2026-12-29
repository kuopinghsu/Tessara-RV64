// Data on their way through the memory: small loops in which a load needs the bytes of a store shortly before it.  One line for
// each: cycles for a round, what is left of them for the way from the store to the load after the other instructions of the chain,
// and per round the loads with data of a waiting store (fwd), attempts that found no data (data) or an unknown address (addr), starts
// from the load queue (again), and restarts because the order was wrong (order), see docs/performance-counters.md.
#include <stdint.h>
#include <stdio.h>
#include "tessara_pmu.h"
#define cyc() ({ uint64_t v; asm volatile("fence; csrr %0,mcycle" : "=r"(v)); v; })
static uint64_t buf[4096] __attribute__((aligned(4096)));
typedef void (*fn)(long);
enum { NEV = 5 };
static const int ev[NEV] = {PMU_LD_FWD, PMU_LD_WAIT_ST, PMU_LD_WAIT_STA, PMU_LD_RETRY, PMU_ORDER};

static void num(uint64_t v, long n) {          // v / n with two digits
  uint64_t c = (v * 100 + n / 2) / n;
  printf(" %3d.%02d", (int)(c / 100), (int)(c % 100));
}
// rest: cycles of the other instructions of the chain, 0 if there is none; k: ways from a store to a load in a round
static void run(const char *name, fn f, long n, int rest, int k) {
  uint64_t c[NEV + 1];
  f(n / 4);                                    // branch and dependence predictors learn the loop
  for (int i = 0; i < NEV; i++) c[i] = pmu_read(3 + i);
  uint64_t t = cyc();
  f(n);
  t = cyc() - t;
  for (int i = 0; i < NEV; i++) c[i] = pmu_read(3 + i) - c[i];
  printf("  %s", name);
  num(t, n);
  if (rest || k) num(t - (uint64_t)rest * n > t ? 0 : t - (uint64_t)rest * n, n * k);
  else printf("      -");
  for (int i = 0; i < NEV; i++) num(c[i], n);
  printf("\n");
}

// a loop of n rounds; p is in t0, the value that goes round in t1 and ft1, a constant 1 in t2 and ft2
#define LOOP(name, body)                                                                                                     \
  static void name(long n) {                                                                                                 \
    asm volatile("mv t0,%1; li t1,1; li t2,1; fcvt.d.l ft1,t1; fcvt.d.l ft2,t2; .balign 64; 1: " body                         \
                 "; addi %0,%0,-1; bnez %0,1b" : "+r"(n) : "r"(buf)                                                           \
                 : "t0", "t1", "t2", "t3", "t4", "t5", "t6", "a2", "a3", "a4", "a5", "a6", "a7", "s2", "s3", "s4", "s5", "ft1", "ft2", "ft3", "memory"); \
  }

// ---- load and store of the same size, a smaller load
LOOP(c8, "sd t1,0(t0); ld t1,0(t0); addi t1,t1,1")
LOOP(c4, "sw t1,0(t0); lw t1,0(t0); addi t1,t1,1")
LOOP(c2, "sh t1,0(t0); lhu t1,0(t0); addi t1,t1,1")
LOOP(c1, "sb t1,0(t0); lbu t1,0(t0); addi t1,t1,1")
LOOP(c84, "sd t1,0(t0); lw t1,4(t0); addi t1,t1,1")
LOOP(c81, "sd t1,0(t0); lbu t1,3(t0); addi t1,t1,1")
LOOP(cfd, "fsd ft1,0(t0); fld ft1,0(t0); fadd.d ft1,ft1,ft2")
LOOP(cfi, "fsd ft1,0(t0); ld t1,0(t0); addi t1,t1,1; fmv.d.x ft1,t1")
// ---- bytes from two places
LOOP(m44, "sw t1,0(t0); sw t1,4(t0); ld t1,0(t0); addi t1,t1,1")
LOOP(m1c, "sb t1,3(t0); ld t1,0(t0); addi t1,t1,1")
// ---- 8 bytes stored and read back between other work, so that the store has its data long before the load runs
LOOP(old, "sd t1,0(t0); mul t3,t1,t2; mul t3,t3,t2; mul t3,t3,t2; mul t3,t3,t2; and t3,t3,x0; add t3,t3,t0; ld t1,0(t3); addi t1,t1,1")
// ---- data that come late, address that comes late: always to the place of the load, never, in one of eight rounds
LOOP(ldat, "mul t1,t1,t2; mul t1,t1,t2; mul t1,t1,t2; sd t1,0(t0); ld t1,0(t0); addi t1,t1,1")
LOOP(ladr, "mul t3,t1,t2; mul t3,t3,t2; and t3,t3,x0; add t3,t3,t0; sd t1,0(t3); ld t1,0(t0); addi t1,t1,1")
LOOP(ladn, "mul t3,t1,t2; mul t3,t3,t2; and t3,t3,x0; add t3,t3,t0; sd t1,64(t3); ld t4,0(t0); add t1,t1,t4; addi t1,t1,1")
LOOP(lad8, "andi t3,%0,7; snez t3,t3; slli t3,t3,6; mul t3,t3,t2; mul t3,t3,t2; add t3,t3,t0; sd t1,0(t3); ld t4,0(t0); andi t4,t4,1; add t1,t1,t4; addi t1,t1,1")
// ---- a store with the same offset in another page before the load, two of them
LOOP(ali, "lui t3,1; add t3,t3,t0; and t5,t1,x0; add t5,t5,t0; sd t1,0(t3); ld t4,0(t5); add t1,t1,t4; addi t1,t1,1")
LOOP(al2, "lui t3,1; add t3,t3,t0; lui t6,2; add t6,t6,t0; and t5,t1,x0; add t5,t5,t0; sd t1,0(t3); sd t1,0(t6); ld t4,0(t5); add t1,t1,t4; addi t1,t1,1")
// ---- counter in memory, four counters chosen by a random number, two counters in turn
LOOP(cnt, "lw t1,0(t0); addiw t1,t1,1; sw t1,0(t0); xor t3,t3,t2; add t4,t4,t3; xor t5,t5,t4")
LOOP(his, "slli t3,t2,13; xor t2,t2,t3; srli t3,t2,7; xor t2,t2,t3; slli t3,t2,17; xor t2,t2,t3; andi t3,t2,24; add t3,t3,t0; ld t4,0(t3); addi t4,t4,1; sd t4,0(t3)")
LOOP(two, "andi t3,%0,1; sh3add t3,t3,t0; ld t4,0(t3); addi t4,t4,1; sd t4,0(t3)")
// ---- four values stored one after the other and read back at once
LOOP(rec, "sd a2,0(t0); sd a3,8(t0); sd a4,16(t0); sd a5,24(t0); ld a2,0(t0); ld a3,8(t0); ld a4,16(t0); ld a5,24(t0); addi a2,a2,1; addi a3,a3,1; addi a4,a4,1; addi a5,a5,1")

// ---- a function that saves registers, and one that calls it
asm(".balign 64; stlf_g: addi sp,sp,-32; sd ra,24(sp); sd s2,16(sp); sd s3,8(sp); mv s2,a0; addi s3,a0,3; add a0,s2,s3; ld ra,24(sp); ld s2,16(sp); ld s3,8(sp); addi sp,sp,32; ret;"
    ".balign 64; stlf_f: addi sp,sp,-32; sd ra,24(sp); sd s2,16(sp); sd s3,8(sp); mv s2,a0; call stlf_g; add a0,a0,s2; mv s3,a0; call stlf_g; add a0,a0,s3; ld ra,24(sp); ld s2,16(sp); ld s3,8(sp); addi sp,sp,32; ret");
static void fun(long n) {
  asm volatile("li s2,1; li s3,2; 1: li a0,5; call stlf_f; addi s2,s2,1; addi s3,s3,1; addi %0,%0,-1; bnez %0,1b" : "+r"(n) :: "ra", "a0", "s2", "s3", "memory");
}
// ---- copies whose target begins 8, 16 or 1 bytes behind the source: each round reads what an earlier one has written
static void cpy(long n, long d) {
  uint64_t *p = buf + 64, *q = p + d;
  asm volatile("1: ld t1,0(%1); sd t1,0(%2); addi %1,%1,8; addi %2,%2,8; addi %0,%0,-1; bnez %0,1b" : "+r"(n), "+r"(p), "+r"(q) :: "t1", "memory");
}
static void cpy8(long n) { cpy(n, 1); }
static void cpy16(long n) { cpy(n, 2); }
static void cpy1(long n) {
  uint8_t *p = (uint8_t *)buf, *q = p + 1;
  asm volatile("1: lbu t1,0(%1); sb t1,0(%2); addi %1,%1,1; addi %2,%2,1; addi %0,%0,-1; bnez %0,1b" : "+r"(n), "+r"(p), "+r"(q) :: "t1", "memory");
}
// ---- queue of eight places: both positions and the values are in memory; a value goes in and comes out again
static void que(long n) {
  buf[0] = buf[1] = 0;
  asm volatile("li t1,1; .balign 64; 1: ld t3,0(%1); sh3add t4,t3,%1; sd t1,64(t4); addi t3,t3,1; andi t3,t3,7; sd t3,0(%1);"
               "ld t5,8(%1); sh3add t4,t5,%1; ld t1,64(t4); addi t5,t5,1; andi t5,t5,7; sd t5,8(%1); addi t1,t1,1; addi %0,%0,-1; bnez %0,1b"
               : "+r"(n) : "r"(buf) : "t1", "t3", "t4", "t5", "memory");
}
// ---- random number and table as in the program crc32 of Embench-IoT
static void crc(long n) {
  static uint32_t seed; static uint32_t tab[256]; uint32_t c = ~0u; (void)n;
  for (int i = 0; i < 256; i++) tab[i] = i * 0x01010101u;
  for (long i = 0; i < n; i++) {
    seed = seed * 1103515245u + 12345u;
    asm volatile("" ::: "memory");
    c = tab[(c ^ (seed >> 16)) & 255] ^ (c >> 8);
  }
  asm volatile("" :: "r"(c));
}

int main(void) {
  for (int i = 0; i < NEV; i++) pmu_start(3 + i, ev[i], 0);
  printf("  per round                         cycles    way    fwd   data   addr  again  order\n");
  run("sd, ld                       ", c8, 400, 1, 1);
  run("sw, lw                       ", c4, 400, 1, 1);
  run("sh, lhu                      ", c2, 400, 1, 1);
  run("sb, lbu                      ", c1, 400, 1, 1);
  run("sd, lw of the upper half     ", c84, 400, 1, 1);
  run("sd, lbu                      ", c81, 400, 1, 1);
  run("fsd, fld                     ", cfd, 400, 5, 1);
  run("fsd, ld                      ", cfi, 400, 4, 1);
  run("2 x sw, ld                   ", m44, 400, 1, 1);
  run("sb, ld                       ", m1c, 400, 1, 1);
  run("sd, ld after 12 cycles       ", old, 400, 15, 1);
  run("data 9 cycles late           ", ldat, 400, 10, 1);
  run("address 8 cycles late        ", ladr, 400, 1, 1);
  run("... of another place         ", ladn, 400, 0, 0);
  run("... same place every 8 rounds", lad8, 400, 0, 0);
  buf[0] = 0;
  run("sd to another page, ld       ", ali, 400, 4, 1);
  run("2 x sd to other pages, ld    ", al2, 400, 4, 1);
  run("counter                      ", cnt, 400, 1, 1);
  run("4 counters, random           ", his, 400, 0, 0);
  run("2 counters in turn           ", two, 400, 0, 0);
  run("4 x sd, 4 x ld               ", rec, 400, 1, 1);
  run("calls that save 3 registers  ", fun, 200, 0, 0);
  run("copy, 8 bytes behind         ", cpy8, 400, 0, 1);
  run("copy, 16 bytes behind        ", cpy16, 400, 0, 1);
  run("copy, 1 byte behind          ", cpy1, 400, 0, 1);
  run("queue in memory              ", que, 400, 0, 0);
  run("random number as in crc32    ", crc, 400, 4, 1);
  return 0;
}
