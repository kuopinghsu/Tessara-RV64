// Floating-point throughput: flops per cycle of small kernels whose data stay in the L1 D-cache.
// A fused multiply-add counts as two.  Every kernel checks its result, so the program is also a test without a reference model.
//
//   peak      independent fmadd.d, no memory: the rate of the FP pipes alone
//   daxpy     a[i] += k * b[i]: two loads and a store for each operation
//   dot       sum of a[i] * b[i] in eight parts: two loads for each operation
//   stencil   three points, no reuse of loads by hand
//   poly      degree 6 for each element, double precision; polys: single precision
//   matmul    32 x 32, blocks of 4 x 4 in registers
//   fft       256 complex points, radix 2
//   nbody     16 bodies with a square root and a division for each pair: these are not pipelined
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#define N 496
#define M 32
#define F 256
#define B 16
#define rdcyc() ({ uint64_t v; asm volatile("fence; csrr %0,mcycle" : "=r"(v)); v; })
#define NOINL __attribute__((noinline))
#define AGAIN asm volatile("" ::: "memory")  // the next round must read and write its data again
extern void setStats(int on);
extern void finish(int code) __attribute__((noreturn));

// the arrays start 1/3 of 4 KiB apart in the lower 12 address bits: loads are not held up by stores to another array that look like the same place
static struct { double a[N], pa[186], b[N], pb[186], c[N]; } __attribute__((aligned(64))) z;
static float fa[N], fc[N];
static double ma[M][M], mb[M][M], mc[M][M];
static double re[F], im[F], wr[F / 2], wi[F / 2];
static double px[B], py[B], pz[B], ax[B], ay[B], az[B];
static volatile double one = 1.0, two = 2.0;
static double res;  // of peak and dot

static void init(void) {
  for (int i = 0; i < N; i++) { z.a[i] = i & 15; z.b[i] = (i & 7) + 1; z.c[i] = 0; fa[i] = i & 3; }
  for (int i = 0; i < F; i++) { re[i] = i & 15; im[i] = 0; }
}

static NOINL void peak(int n) {
  double x0 = 0, x1 = 1, x2 = 2, x3 = 3, x4 = 4, x5 = 5, x6 = 6, x7 = 7, x8 = 8, x9 = 9, xa = 10, xb = 11, k = one;
  for (int i = 0; i < n; i++)
    asm volatile("fmadd.d %0,%0,%12,%12; fmadd.d %1,%1,%12,%12; fmadd.d %2,%2,%12,%12; fmadd.d %3,%3,%12,%12;"
                 "fmadd.d %4,%4,%12,%12; fmadd.d %5,%5,%12,%12; fmadd.d %6,%6,%12,%12; fmadd.d %7,%7,%12,%12;"
                 "fmadd.d %8,%8,%12,%12; fmadd.d %9,%9,%12,%12; fmadd.d %10,%10,%12,%12; fmadd.d %11,%11,%12,%12"
                 : "+f"(x0), "+f"(x1), "+f"(x2), "+f"(x3), "+f"(x4), "+f"(x5), "+f"(x6), "+f"(x7), "+f"(x8), "+f"(x9), "+f"(xa), "+f"(xb)
                 : "f"(k));
  res = x0 + x1 + x2 + x3 + x4 + x5 + x6 + x7 + x8 + x9 + xa + xb;
}
static int peak_ok(int n) { return res == 66.0 + 12.0 * n; }

static NOINL void daxpy_k(double k) {
#pragma GCC unroll 8
  for (int i = 0; i < N; i++) z.a[i] += k * z.b[i];
}
static NOINL void daxpy(int n) { for (int r = 0; r < n; r++) { AGAIN; daxpy_k(two); } }
static int daxpy_ok(int n) {
  int ok = 1;
  for (int i = 0; i < N; i++) ok &= z.a[i] == (i & 15) + 2.0 * n * ((i & 7) + 1);
  return ok;
}

static NOINL double dot_k(void) {
  double s0 = 0, s1 = 0, s2 = 0, s3 = 0, s4 = 0, s5 = 0, s6 = 0, s7 = 0;
  for (int i = 0; i < N; i += 8) {
    s0 += z.a[i] * z.b[i];         s1 += z.a[i + 1] * z.b[i + 1]; s2 += z.a[i + 2] * z.b[i + 2]; s3 += z.a[i + 3] * z.b[i + 3];
    s4 += z.a[i + 4] * z.b[i + 4]; s5 += z.a[i + 5] * z.b[i + 5]; s6 += z.a[i + 6] * z.b[i + 6]; s7 += z.a[i + 7] * z.b[i + 7];
  }
  return s0 + s1 + s2 + s3 + s4 + s5 + s6 + s7;
}
static NOINL void dot(int n) {
  double s = 0;
  for (int r = 0; r < n; r++) { AGAIN; s += dot_k(); }
  res = s;
}
static int dot_ok(int n) {
  long e = 0;
  for (int i = 0; i < N; i++) e += (i & 15) * ((i & 7) + 1);
  return res == (double)(e * n);
}

static NOINL void stencil_k(double k0, double k1) {
#pragma GCC unroll 8
  for (int i = 1; i < N - 1; i++) z.c[i] = k0 * z.a[i - 1] + k1 * z.a[i] + k0 * z.a[i + 1];
}
static NOINL void stencil(int n) { for (int r = 0; r < n; r++) { AGAIN; stencil_k(one, two); } }
static int stencil_ok(int n) {
  int ok = 1;
  for (int i = 1; i < N - 1; i++) ok &= z.c[i] == ((i - 1) & 15) + 2 * (i & 15) + ((i + 1) & 15);
  return ok;
}

// integers of this size are exact in both formats
#define POLY(x, k1, k2) (((((((k1) * (x) + (k2)) * (x) + (k1)) * (x) + (k2)) * (x) + (k1)) * (x) + (k2)) * (x) + (k1))
static NOINL void poly_k(double k1, double k2) {
#pragma GCC unroll 4
  for (int i = 0; i < N; i++) { double x = z.a[i]; z.c[i] = POLY(x, k1, k2); }
}
static NOINL void poly(int n) { for (int r = 0; r < n; r++) { AGAIN; poly_k(one, two); } }
static int poly_ok(int n) {
  int ok = 1;
  for (int i = 0; i < N; i++) { long x = i & 15; ok &= z.c[i] == (double)POLY(x, 1L, 2L); }
  return ok;
}
static NOINL void polys_k(float k1, float k2) {
#pragma GCC unroll 4
  for (int i = 0; i < N; i++) { float x = fa[i]; fc[i] = POLY(x, k1, k2); }
}
static NOINL void polys(int n) { for (int r = 0; r < n; r++) { AGAIN; polys_k(one, two); } }
static int polys_ok(int n) {
  int ok = 1;
  for (int i = 0; i < N; i++) { int x = i & 3; ok &= fc[i] == (float)POLY(x, 1, 2); }
  return ok;
}

static NOINL void matmul_k(void) {
  for (int i = 0; i < M; i += 4)
    for (int j = 0; j < M; j += 4) {
      double s[4][4] = {{0}};
#pragma GCC unroll 1
      for (int k = 0; k < M; k++) {
#pragma GCC unroll 4
        for (int y = 0; y < 4; y++) {
          double t = ma[i + y][k];
#pragma GCC unroll 4
          for (int x = 0; x < 4; x++) s[y][x] += t * mb[k][j + x];
        }
      }
#pragma GCC unroll 4
      for (int y = 0; y < 4; y++)
#pragma GCC unroll 4
        for (int x = 0; x < 4; x++) mc[i + y][j + x] = s[y][x];
    }
}
static NOINL void matmul(int n) { for (int r = 0; r < n; r++) { AGAIN; matmul_k(); } }
static int matmul_ok(int n) {
  int ok = 1;
  for (int i = 0; i < M; i++)
    for (int j = 0; j < M; j++) {
      long s = 0;
      for (int k = 0; k < M; k++) s += ((i + k) & 7) * ((k ^ j) & 7);
      ok &= mc[i][j] == (double)s;
    }
  return ok;
}

static NOINL void fft_k(void) {
  for (int h = F / 2, st = 1; h; h >>= 1, st <<= 1)  // decimation in frequency, the results are in bit-reversed order
    for (int g = 0; g < F; g += 2 * h) {
      double *p = re + g, *q = im + g;
      for (int i = 0; i < h; i++) {
        double xr = p[i], xi = q[i], yr = p[i + h], yi = q[i + h], dr = xr - yr, di = xi - yi, c = wr[i * st], s = wi[i * st];
        p[i] = xr + yr; q[i] = xi + yi;
        p[i + h] = dr * c - di * s; q[i + h] = dr * s + di * c;
      }
    }
}
static double near(double x, double y, double e) { double d = x - y; return (d < 0 ? -d : d) < e; }
static NOINL void fft(int n) { for (int r = 0; r < n; r++) { AGAIN; fft_k(); } }  // one round: it works in place
static int fft_ok(int n) {
  double s = 0, e = 0, x = 0;
  for (int i = 0; i < F; i++) { s += i & 15; e += (i & 15) * (i & 15); x += re[i] * re[i] + im[i] * im[i]; }
  return re[0] == s && near(x, e * F, 1e-3);  // the mean, and the energy (Parseval)
}

static NOINL void nbody_k(void) {
  for (int i = 0; i < B; i++) {
    double sx = 0, sy = 0, sz = 0;
    for (int j = 0; j < B; j++) {
      double dx = px[j] - px[i], dy = py[j] - py[i], dz = pz[j] - pz[i], r2 = dx * dx + dy * dy + dz * dz + 0.01;
      double f = 1.0 / (r2 * __builtin_sqrt(r2));
      sx += f * dx; sy += f * dy; sz += f * dz;
    }
    ax[i] = sx; ay[i] = sy; az[i] = sz;
  }
}
static NOINL void nbody(int n) { for (int r = 0; r < n; r++) { AGAIN; nbody_k(); } }
static int nbody_ok(int n) {
  double x = 0, y = 0, z = 0;
  for (int i = 0; i < B; i++) { x += ax[i]; y += ay[i]; z += az[i]; }
  return near(x, 0, 1e-9) && near(y, 0, 1e-9) && near(z, 0, 1e-9);  // equal masses: all forces together are zero
}

static void setup(void) {
  for (int i = 0; i < M; i++) for (int j = 0; j < M; j++) { ma[i][j] = (i + j) & 7; mb[i][j] = (i ^ j) & 7; }
  double c1 = 0.99969881869620422, s1 = -0.024541228522912288, x = 1, y = 0;  // 2 pi / 256
  for (int i = 0; i < F / 2; i++) { wr[i] = x; wi[i] = y; double t = x * c1 - y * s1; y = x * s1 + y * c1; x = t; }
  for (int i = 0; i < B; i++) { px[i] = (i * 7) & 15; py[i] = (i * 5) & 15; pz[i] = i; }
}

#define K(f, n, flops) {#f, f, f##_ok, n, flops}
static const struct { const char *name; void (*run)(int); int (*ok)(int); int n, flops; } k[] = {
  K(peak, 300, 24),         K(daxpy, 8, 2 * N), K(dot, 8, 2 * N), K(stencil, 8, 4 * (N - 2)), K(poly, 4, 12 * N), K(polys, 4, 12 * N),
  K(matmul, 1, 2 * M * M * M), K(fft, 1, 10 * 8 * F / 2), K(nbody, 1, 18 * B * B),
};
int main(void) {
  int bad = 0;
  setup();
  for (unsigned i = 0; i < sizeof k / sizeof *k; i++) {
    init(); k[i].run(1);  // code, data and branch predictors are warm
    init();
    setStats(1);
    uint64_t t = rdcyc();
    k[i].run(k[i].n);
    t = rdcyc() - t;
    setStats(0);
    int ok = k[i].ok(k[i].n);
    unsigned long r = (unsigned long)k[i].n * k[i].flops * 100 / t;
    printf("  FP %s", k[i].name);
    for (int p = strlen(k[i].name); p < 8; p++) printf(" ");
    printf("%7lu cycles  %lu.%02lu flops per cycle%s\n", (unsigned long)t, r / 100, r % 100, ok ? "" : "  WRONG RESULT");
    bad |= !ok;
  }
  finish(bad);
}
