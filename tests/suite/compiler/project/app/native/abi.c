#include "abi.h"
#include <stdarg.h>

Small c_small(Small s) { return (Small){ (int8_t)(s.a - 1), (int16_t)(s.b * 2) }; }
Pair c_pair(Pair p, int32_t k) { return (Pair){ p.a * k, p.b - k }; }
Point c_point(Point p, double by) { return (Point){ p.z * by, p.x * by, p.y * by }; }
Mixed c_mixed(Mixed m) { return (Mixed){ m.x / 2, m.n + 1 }; }
Big c_big(Big b, int64_t k) {
  for (int i = 0; i < 5; i++) b.v[i] += k * i;
  return b;
}

/* Every argument at its own weight, so that two swapped show. */
int64_t c_many(int8_t a, uint8_t b, int16_t c, float d, int64_t e, double f, int64_t g,
               int32_t h, int64_t i, int64_t j, int8_t k, Pair p, int64_t l) {
  return a + b * 2 + c * 3 + (int64_t)(d * 4) + e * 5 + (int64_t)(f * 6) + g * 7 + h * 8 +
         i * 9 + j * 10 + k * 11 + p.a * 12 + p.b * 13 + l * 14;
}

int64_t c_sum(int32_t n, ...) {
  va_list ap;
  va_start(ap, n);
  double sum = 0;
  for (int i = 0; i < n; i++) sum += i % 2 ? va_arg(ap, double) : (double)va_arg(ap, int64_t);
  va_end(ap);
  return (int64_t)sum;
}

int64_t c_apply(Pair (*f)(Pair, Point), Pair p) {
  Pair r = f(p, (Point){ 1, 2, 3 });
  return r.a * 1000 + r.b;
}

extern int64_t from_coil(int8_t n, double x);
int64_t c_through(int64_t n) { return from_coil((int8_t)n, 0.5); }
