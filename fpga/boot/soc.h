// Devices of the FPGA system, see fpga/rtl/lv_soc_pkg.sv
#pragma once
#include <stdint.h>
#define REG8(a)  (*(volatile uint8_t *)(uintptr_t)(a))
#define REG32(a) (*(volatile uint32_t *)(uintptr_t)(a))
#define REG64(a) (*(volatile uint64_t *)(uintptr_t)(a))
#define FINISH     REG32(0x00100000)
#define DDR_READY  REG32(0x00101000)
#define CLK_MHZ    REG32(0x00101004)
#define ISSUES     REG32(0x00101008)
#define START(n)   REG64(0x00101020 + 8 * (n))     // from the loader: address, a1, region for zeros
#define MSIP       REG32(0x02000000)
#define MTIMECMP   REG64(0x02004000)
#define MTIME      REG64(0x0200bff8)   // 10 MHz
#define PLIC_PRIO(n) REG32(0x0c000000 + 4 * (n))
#define PLIC_EN      REG32(0x0c002000)
#define PLIC_THR     REG32(0x0c200000)
#define PLIC_CLAIM   REG32(0x0c200004)
#define UART(n)    REG8(0x10000000 + (n))
#define DDR_BASE   0x80000000ul
#define DDR_SIZE   0x40000000ul

#define csr_read(r)     ({ uint64_t v_; asm volatile("csrr %0, " #r : "=r"(v_)); v_; })
#define csr_write(r, v) asm volatile("csrw " #r ", %0" :: "r"((uint64_t)(v)))
#define csr_set(r, v)   asm volatile("csrs " #r ", %0" :: "r"((uint64_t)(v)))
#define csr_clear(r, v) asm volatile("csrc " #r ", %0" :: "r"((uint64_t)(v)))
// cbo.flush: write the line back to the memory and forget it (Zicbom; .insn for older assemblers)
static inline void flush(const volatile void *p) { asm volatile(".insn i 0x0f, 2, x0, %0, 2" :: "r"(p) : "memory"); }

static inline void putch(int c) { while (!(UART(5) & 0x20)) ; UART(0) = c; }
static inline void print(const char *s) { for (; *s; s++) { if (*s == '\n') putch('\r'); putch(*s); } }
static inline void print_dec(uint64_t v) { char b[20]; int n = 0; do b[n++] = '0' + v % 10; while (v /= 10); while (n) putch(b[--n]); }
static inline void print_hex(uint64_t v, int digits) { while (digits--) putch("0123456789abcdef"[v >> (4 * digits) & 15]); }
