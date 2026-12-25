/* user-mode floating point and threads-of-control check: several processes keep
   FP state live across context switches and compare the results */
#include <math.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <unistd.h>
static double work(int seed) {
  double x = seed, s = 0; float f = seed;
  for (int i = 1; i < 6000; i++) { x = x * 1.000123 + 1.0 / i; s += sqrt(x) / (i + 0.5); f = f * 0.999f + (float)s; }
  return s + f;
}
int main(void) {
  double ref[4]; int bad = 0;
  for (int i = 0; i < 4; i++) ref[i] = work(i + 1);
  for (int i = 0; i < 4; i++) if (!fork()) { int e = 0; for (int k = 0; k < 4; k++) { if (work(i + 1) != ref[i]) e = 1; sched_yield(); } _exit(e); }
  for (int i = 0; i < 4; i++) { int st; wait(&st); bad |= st; }
  printf("fptest: %.12g %.12g %s\n", ref[0], ref[3], bad ? "MISMATCH" : "ok");
  return bad != 0;
}
