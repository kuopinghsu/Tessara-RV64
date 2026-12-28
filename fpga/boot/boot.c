// Boot program of the FPGA system, in the boot memory: says which core this is, checks the DDR4, and waits for a program.
// A program comes over the JTAG cable of the FPGA (make run): it is in the memory already and START has its address.  Or it
// comes over the UART (make run-uart), or a debugger loads it and sets the program counter.
//
// Commands over the UART, numbers with the lowest byte first:
//     L address(8) length(4) data...  load;  answer: K and the check value, 8 hexadecimal digits
//     Z address(8) length(8)          fill with zeros;  answer: K
//     G address(8) a1(8)              start there;  answer: K
#include "soc.h"
void start(uint64_t addr, uint64_t a1) __attribute__((noreturn));

void trap(uint64_t cause, uint64_t epc, uint64_t tval) {
  print("\ntrap: mcause "); print_hex(cause, 16); print(" mepc "); print_hex(epc, 16); print(" mtval "); print_hex(tval, 16); print("\n");
  for (;;) asm volatile("wfi");
}

// One line at the beginning, and one at each distance of a power of two behind it: finds data and address lines that do not
// work.  Every line is written, forgotten by the cache and read again.  The old contents come back afterwards.
#define LINES 25
static uint64_t old[LINES][8];
static volatile uint64_t *line(int i) { return (volatile uint64_t *)(DDR_BASE + (i ? 32ul << i : 0)); }
static uint64_t pattern(int i, int k, int inv) {
  uint64_t v = (0x0123456789abcdeful << k | 0x0123456789abcdeful >> (63 - k) >> 1) ^ (uint64_t)i * 0x0101010101010101ul;
  return inv ? ~v : v;
}
static int check_ddr(void) {
  int bad = 0;
  for (int i = 0; i < LINES; i++) for (int k = 0; k < 8; k++) old[i][k] = line(i)[k];
  for (int inv = 0; inv < 2; inv++) {
    for (int i = 0; i < LINES; i++) { for (int k = 0; k < 8; k++) line(i)[k] = pattern(i, k, inv); flush(line(i)); }
    asm volatile("fence");
    for (int i = 0; i < LINES; i++) for (int k = 0; k < 8; k++) {
      uint64_t v = line(i)[k], w = pattern(i, k, inv);
      if (v == w) continue;
      if (!bad++) { print("\n  first error at "); print_hex((uint64_t)&line(i)[k], 16); print(": "); print_hex(v, 16); print(" instead of "); print_hex(w, 16); }
    }
  }
  for (int i = 0; i < LINES; i++) for (int k = 0; k < 8; k++) line(i)[k] = old[i][k];
  return bad;
}

// a byte from the UART, -1 after one second without any
static int getch(void) {
  uint64_t t = MTIME;
  while (!(UART(5) & 1)) if (MTIME - t > 10000000) return -1;
  return UART(0);
}
static int get(uint64_t *v, int n) {
  *v = 0;
  for (int i = 0; i < n; i++) { int c = getch(); if (c < 0) return 0; *v |= (uint64_t)c << (8 * i); }
  return 1;
}

static void zero(uint64_t a, uint64_t n) {
  uint8_t *p = (uint8_t *)a;
  for (; n && ((uint64_t)p & 7); n--) *(volatile uint8_t *)p++ = 0;
  for (; n >= 8; n -= 8, p += 8) *(volatile uint64_t *)p = 0;
  for (; n; n--) *(volatile uint8_t *)p++ = 0;
}
static void go(uint64_t a, uint64_t a1) { while (!(UART(5) & 0x40)) ; start(a, a1); }

int main(void) {
  UART(3) = 0x83; UART(0) = 1; UART(1) = 0; UART(3) = 3; UART(1) = 0; UART(2) = 7;     // 115200 baud, 8N1, FIFOs on
  print("\nTessara-RV64 on XCKU5P: "); print_dec(ISSUES); print("-issue core, "); print_dec(CLK_MHZ); print(" MHz\nDDR4: ");
  uint64_t t = MTIME;
  while (!DDR_READY && MTIME - t < 20000000) ;
  uint64_t at = START(0);
  if (!DDR_READY) print("calibration failed\n");
  else if (at) {
    print("start "); print_hex(at, 16); print("\n");
    zero(START(2), START(3));
    uint64_t a1 = START(1);
    START(0) = 0;
    go(at, a1);
  }
  else { int bad = check_ddr(); if (bad) { print("\n  "); print_dec(bad); print(" of 400 words wrong\n"); } else { print_dec(DDR_SIZE >> 20); print(" MiB ok\n"); } }
  // The message only at the beginning, after a carriage return and after an error, not after an answer: the next command may
  // already be on its way then, and the UART keeps only 16 bytes of it.
  for (int say = 1;;) {
    if (say) print("waiting for a program: make run\n");
    int c;
    do { while (!(UART(5) & 1)) ; c = UART(0); } while (c != 'L' && c != 'Z' && c != 'G' && c != '\r');
    uint64_t a, n;
    say = c == '\r';
    if (say) continue;
    if (!get(&a, 8) || !get(&n, c == 'L' ? 4 : 8)) { print("timeout\n"); say = 1; continue; }
    if (c == 'L') {
      uint32_t s1 = 1, s2 = 0;                                                          // like Adler-32, modulo 2^16
      uint8_t *p = (uint8_t *)a;
      for (; n; n--) { int d = getch(); if (d < 0) break; *p++ = d; s1 += d; s2 += s1; }
      if (n) { print("timeout\n"); say = 1; continue; }
      putch('K'); print_hex((s2 << 16) | (s1 & 0xffff), 8); print("\n");
    } else if (c == 'Z') { zero(a, n); print("K\n"); }
    else { print("K\n"); go(a, n); }
  }
}
