#include <stdint.h>
/* One struct for each way the C ABIs pass one: in one register, in two, in
   floating-point registers, in both kinds, and in memory. */
typedef struct { int8_t a; int16_t b; } Small;
typedef struct { int64_t a; int32_t b; } Pair;
typedef struct { double x, y, z; } Point;
typedef struct { float x; int64_t n; } Mixed;
typedef struct { int64_t v[5]; } Big;

Small c_small(Small s);
Pair c_pair(Pair p, int32_t k);
Point c_point(Point p, double by);
Mixed c_mixed(Mixed m);
Big c_big(Big b, int64_t k);
int64_t c_many(int8_t a, uint8_t b, int16_t c, float d, int64_t e, double f, int64_t g,
               int32_t h, int64_t i, int64_t j, int8_t k, Pair p, int64_t l);
int64_t c_sum(int32_t n, ...);
/* calls back into Coil */
int64_t c_apply(Pair (*f)(Pair, Point), Pair p);
int64_t c_through(int64_t n);
