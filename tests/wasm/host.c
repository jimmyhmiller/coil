/* Run against the same JavaScript host as Coil binaries at both pointer widths.
   The side module uses no static data or independent shadow stack. */
typedef int (*callback)(int);
#ifdef SIDE_MODULE
int via_c(callback f, int n) { return f(n) + 3; }
#else
typedef __SIZE_TYPE__ size;
typedef unsigned long long word;
extern int via_c(callback, int);
extern double round(double), nearbyint(double), fma(double, double, double);
extern float fmaf(float, float, float);
extern void *dlsym(void *, const char *);
extern char *dlerror(void);
extern void *malloc(size), *calloc(size, size), *realloc(void *, size);
extern int posix_memalign(void **, size, size);
extern void free(void *);
extern size strlen(const char *);
extern int puts(const char *), atexit(void (*)(void));

static int inc(int n) { return n + 1; }
int times2(int n) { return n * 2; }
int token = 17;
static void done(void) { puts("atexit"); }

static word bits(double x) {
    union { double f; word u; } v = { x };
    return v.u;
}

__attribute__((export_name("main"))) int entry(int argc, char **argv) {
    if (argc != 2 || argv[2] || strlen(argv[1]) != 3 || argv[1][0] != 'a') return 1;
    union { word u; double f; } snan = { 0x7ff0000000000007ull };
    if (!(bits(round(snan.f)) & (1ull << 51))) return 2;
    if (!(bits(fma(1., 1., snan.f)) & (1ull << 51))) return 3;
    if (fma(1 + 0x1p-52, 1 - 0x1p-52, -1) != -0x1p-104) return 4;
    if (fmaf(1 + 0x1p-23f, 1 - 0x1p-23f, -1) != -0x1p-46f) return 5;
    if (round(-0.5) != -1 || nearbyint(2.5) != 2 || nearbyint(-3.5) != -4
        || bits(nearbyint(-0.5)) != (1ull << 63) || bits(round(-0.1)) != (1ull << 63)) return 6;
    void *q = 0;
    if (posix_memalign(&q, 3, 19) != 22 || q) return 7;
    if (posix_memalign(&q, 1024, 19) || !q || ((size)q & 1023)) return 8;
    unsigned char *p = malloc(1);
    if (!p || p == q) return 9;
    p[0] = 42;
    p = realloc(p, 500000);
    if (!p || p[0] != 42 || realloc(p, (size)-1) || p[0] != 42) return 10;
    p[499999] = 99;
    free(p);
    free(q);
    if (calloc((size)-1, 17)) return 11;
    p = calloc(50000, 10);
    if (!p || p[0] || p[499999]) return 12;
    free(p);
    if (via_c(inc, 13) != 17) return 13;
    callback f = (callback)dlsym(0, "times2");
    if (!f || f(21) != 42 || (callback)dlsym(0, "times2") != f) return 14;
    if (dlsym(0, "token") != &token) return 15;
    int (*via)(callback, int) = dlsym(0, "via_c");
    if (!via || via(f, 21) != 45) return 16;
    if (dlsym(0, "missing") || !dlerror() || dlerror()) return 17;
    if (atexit(done)) return 18;
    return 0;
}
#endif
