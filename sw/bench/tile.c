// Pictures stored in rows (TILED=0) or in tiles of 256 bytes x 8 rows (TILED=1, the format of the vector graphics core vg.dev):
// cycles for each pixel of typical picture work.  Both programs must print the same sums.
// A picture has 1920 x 512 pixels of 4 bytes; the work stays in a window of 256 x 256 pixels, 256 KiB: much more than the data cache holds.
#include <stdint.h>
#include <stdio.h>
#define W 1920
#define STRIDE (W * 4)
#define N 256
#define X0 64
#define Y0 8
typedef uint32_t P;
static uint8_t *const SRC = (uint8_t *)0x80200000, *const DST = (uint8_t *)0x80800000;   // outside of the program, multiples of 2048
static inline P *at(uint8_t *b, long x, long y) {
#if TILED
  return (P *)(b + (y & ~7l) * STRIDE + ((x >> 6) << 11) + ((y & 7) << 8) + ((x & 63) << 2));
#else
  return (P *)(b + y * STRIDE + (x << 2));
#endif
}
// a run of pixels of one row without a gap, and the step to the next row
static inline long run(long x, long left) { long r = TILED ? 64 - (x & 63) : left; return r < left ? r : left; }
static inline P *down(P *p, long y) { return (P *)((uint8_t *)p + (TILED ? ((y & 7) == 7 ? 8l * STRIDE - 7 * 256 : 256) : STRIDE)); }
#define csrr(r) ({ uint64_t v; asm volatile("fence; csrr %0," #r : "=r"(v)); v; })
static uint32_t seed; static uint32_t rnd(void) { seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5; return seed; }
static uint32_t mix(uint32_t h, uint32_t v) { return (h ^ v) * 0x01000193u; }
static uint32_t sum_dst(void) { uint32_t h = 1; for (long y = Y0; y < Y0 + N; y++) for (long x = X0; x < X0 + N; x++) h = mix(h, *at(DST, x, y)); return h; }
static P blend(P d, P s) {                                               // s over d with a quarter of s
  uint32_t rb = ((d & 0xff00ff) * 3 + (s & 0xff00ff)) >> 2 & 0xff00ff, ag = ((d >> 8 & 0xff00ff) * 3 + (s >> 8 & 0xff00ff)) >> 2 & 0xff00ff; return rb | ag << 8;
}
static void clean(void) { static uint64_t d[8192] __attribute__((aligned(64))); for (int i = 0; i < 8192; i += 8) *(volatile uint64_t *)&d[i]; }   // 64 KiB through the cache: every measurement starts without the picture

static uint32_t rows(void) { uint32_t s = 0; for (long y = Y0; y < Y0 + N; y++) for (long x = X0, r; x < X0 + N; x += r) { r = run(x, X0 + N - x); const P *p = at(SRC, x, y); for (long i = 0; i < r; i++) s += p[i]; } return s; }
static uint32_t blocks(void) {                                           // the same, 64 x 8 pixels at a time: the order of the tiles
  uint32_t s = 0; for (long y = Y0; y < Y0 + N; y += 8) for (long x = X0; x < X0 + N; x += 64) for (long j = 0; j < 8; j++) { const P *p = at(SRC, x, y + j); for (long i = 0; i < 64; i++) s += p[i]; } return s; }
static uint32_t columns(void) { uint32_t s = 0; for (long x = X0; x < X0 + N; x++) { P *p = at(SRC, x, Y0); for (long y = Y0; y < Y0 + N; y++) { s += *p; p = down(p, y); } } return s; }
static uint32_t rects(void) { seed = 77; for (int k = 0; k < 64; k++) { long x0 = X0 + rnd() % (N - 32), y0 = Y0 + rnd() % (N - 32); P c = rnd();
  for (long y = y0; y < y0 + 32; y++) for (long x = x0, r; x < x0 + 32; x += r) { r = run(x, x0 + 32 - x); P *p = at(DST, x, y); for (long i = 0; i < r; i++) p[i] = c; } } return 0; }
static uint32_t glyphs(void) { seed = 99; for (int k = 0; k < 256; k++) { long x0 = X0 + rnd() % (N - 16), y0 = Y0 + rnd() % (N - 16); P c = rnd();
  for (long y = y0; y < y0 + 16; y++) for (long x = x0, r; x < x0 + 16; x += r) { r = run(x, x0 + 16 - x); P *p = at(DST, x, y); for (long i = 0; i < r; i++) p[i] = blend(p[i], c); } } return 0; }
static uint32_t turn90(void) { for (long y = 0; y < N; y++) { P *q = at(DST, X0 + N - 1 - y, Y0); for (long x = X0, r; x < X0 + N; x += r) { r = run(x, X0 + N - x); const P *p = at(SRC, x, Y0 + y);
  for (long i = 0; i < r; i++) { *q = p[i]; q = down(q, Y0 + x - X0 + i); } } } return 0; }
static uint32_t turn30(void) {                                           // nearest texel, 16.16 fixed point: cos = 56756, sin = 32768
  for (long y = 0; y < N; y++) { long u = 56756l * (-N / 2) + 32768l * (y - N / 2) + ((long)(N / 2) << 16), v = -32768l * (-N / 2) + 56756l * (y - N / 2) + ((long)(N / 2) << 16);
    for (long x = X0, r; x < X0 + N; x += r) { r = run(x, X0 + N - x); P *q = at(DST, x, Y0 + y); for (long i = 0; i < r; i++, u += 56756, v -= 32768) { unsigned long a = u >> 16, b = v >> 16; q[i] = a < N && b < N ? *at(SRC, X0 + a, Y0 + b) : 0; } } } return 0; }
static uint32_t blur(void) {                                             // mean of 4 rows
  for (long y = Y0; y < Y0 + N - 3; y++) for (long x = X0, r; x < X0 + N; x += r) { r = run(x, X0 + N - x); const P *a = at(SRC, x, y), *b = at(SRC, x, y + 1), *c = at(SRC, x, y + 2), *d = at(SRC, x, y + 3); P *q = at(DST, x, y);
    for (long i = 0; i < r; i++) { uint32_t rb = (a[i] & 0xff00ff) + (b[i] & 0xff00ff) + (c[i] & 0xff00ff) + (d[i] & 0xff00ff), ag = (a[i] >> 8 & 0xff00ff) + (b[i] >> 8 & 0xff00ff) + (c[i] >> 8 & 0xff00ff) + (d[i] >> 8 & 0xff00ff);
      q[i] = (rb >> 2 & 0xff00ff) | (ag >> 2 & 0xff00ff) << 8; } } return 0; }

int main(void) {
  static const struct { const char *name; uint32_t (*f)(void); int px; int dst; } K[] = {{"read, row by row", rows, N * N, 0}, {"read, 64x8 blocks", blocks, N * N, 0}, {"read, by columns", columns, N * N, 0},
    {"fill 32x32 rectangles", rects, 64 * 32 * 32, 1}, {"blend 16x16 glyphs", glyphs, 256 * 16 * 16, 1}, {"turn by 90 degrees", turn90, N * N, 1}, {"turn by 30 degrees", turn30, N * N, 1}, {"blur over 4 rows", blur, N * (N - 3), 1}};
  for (long y = Y0; y < Y0 + N; y++) for (long x = X0, r; x < X0 + N; x += r) { r = run(x, X0 + N - x); P *p = at(SRC, x, y), *q = at(DST, x, y); for (long i = 0; i < r; i++) { p[i] = (uint32_t)(x + i) * 0x9e3779b1u ^ (uint32_t)y * 0x85ebca77u; q[i] = 0; } }
  for (unsigned k = 0; k < sizeof K / sizeof *K; k++) {
    clean(); uint64_t c = csrr(mcycle), n = csrr(minstret); uint32_t s = K[k].f(); c = csrr(mcycle) - c; n = csrr(minstret) - n; if (K[k].dst) s = sum_dst();
    printf("TILE %s | %d pixels | %lu cycles | %lu instructions | sum %x\n", K[k].name, K[k].px, c, n, s);
  }
  return 0;
}
