/* A separate producer of C ABI signatures in both directions. */
#include <stdarg.h>
#include <stdint.h>

typedef struct { int32_t x, y; } Pair;
typedef struct { int16_t x; } Tiny;
typedef struct { double x, y; } Point;
typedef struct { double x; } Real;
typedef struct { int64_t a, b, c; } Large;
typedef struct { Tiny tiny; } Wrapped;
#ifdef __SIZEOF_INT128__
typedef unsigned __int128 Wide;
#else
typedef unsigned _BitInt(128) Wide;
#endif

extern Pair coil_flip(Pair);
extern Wrapped coil_unwrap(Wrapped);
extern Real coil_dbl(Real);
extern Point coil_point(Point, Large);
extern int64_t coil_callbacks(int32_t);
extern int64_t coil_mix(int8_t, uint16_t, int32_t *, float, Pair);
extern Wide coil_next128(Wide);
typedef int32_t *(*Step)(int32_t *);
extern Step coil_step_fn(void);
extern int32_t *coil_twice(int32_t *);

Pair c_flip(Pair p) {
    int32_t t = p.x;
    p.x = p.y;
    p.y = t;
    return p;
}
int64_t c_take(Point p, Large v) { return p.x + p.y + v.a + v.b + v.c; }
int64_t c_apply(Pair (*make)(int32_t), int32_t (*neg)(int32_t), int32_t n) {
    Pair p = make(n);
    return 5LL * p.x + neg(p.y);
}
Wide c_inc(Wide n) { return n + 1; }
int64_t c_mix(int tag, ...) {
    if (!tag) return 17;
    va_list ap;
    va_start(ap, tag);
    if (tag == 2) {
        Pair p = va_arg(ap, Pair);
        int n = va_arg(ap, int);
        va_end(ap);
        return 3LL * p.x + p.y + n;
    }
    int a = va_arg(ap, int);
    int b = va_arg(ap, int);
    int c = *va_arg(ap, int32_t *);
    double d = va_arg(ap, double);
    Pair p = va_arg(ap, Pair);
    va_end(ap);
    return a + b * 2 + c * 3 + d * 4 + p.x + p.y;
}

int check_abi(void) {
    int32_t cells[3] = {11, 22, 33};
    Step step = coil_step_fn();
    if (!step || step(0) || coil_twice(0)) return 8;
    if (step(cells) != cells + 1 || coil_twice(cells) != cells + 2) return 9;
    for (int32_t i = -512; i <= 512; i++) {
        Pair p = {i, i + 7};
        Pair f = coil_flip(p);
        if (f.x != i*2 + 7 || f.y != i) return 1;
        Wrapped w = {{i}};
        if (coil_unwrap(w).tiny.x != i + 5) return 2;
        if (coil_dbl((Real){i + 0.25}).x != 2*i + 0.5) return 3;
        Point q = coil_point((Point){i, 7}, (Large){9, i, 3});
        if (q.x != 3*i + 19 || q.y != 10) return 4;
        if (coil_callbacks(i) != 3*i - 6) return 5;
        if (coil_mix(-13, 64000, &i, 0.25f, p) != 17-13+128000+i*3+1+i+i+7+4*i+7-7) return 6;
        Wide n = ((Wide)(uint32_t)i << 64) | (uint64_t)i;
        if (coil_next128(n) != n + 2) return 7;
    }
    return 0;
}
