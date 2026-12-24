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
extern int printf(const char *, ...), dprintf(int, const char *, ...);
extern int snprintf(char *, size, const char *, ...);
extern int vsnprintf(char *, size, const char *, __builtin_va_list);
extern int open(const char *, int, ...), close(int);
extern long long lseek(int, long long, int);
extern __PTRDIFF_TYPE__ read(int, void *, size), write(int, const void *, size);
extern int *__errno_location(void);
extern char *strerror(int);
extern char *getenv(const char *);
extern int setenv(const char *, const char *, int), unsetenv(const char *);
extern void *opendir(const char *), *readdir(void *);
extern int closedir(void *), unlink(const char *), rmdir(const char *);
extern void *memchr(const void *, int, size);
extern long strtol(const char *, char **, int);
extern word strtoull(const char *, char **, int);
extern double strtod(const char *, char **);
extern float strtof(const char *, char **);
extern int strcmp(const char *, const char *), strncmp(const char *, const char *, size);
typedef int (*order)(const void *, const void *);
extern void qsort(void *, size, size, order);
extern void *bsearch(const void *, const void *, size, size, order);
typedef struct { long quot, rem; } LongDiv;
extern LongDiv ldiv(long, long);
typedef struct { long long sec, ns; } Time;
extern int clock_gettime(int, Time *), nanosleep(const Time *, Time *);

static int inc(int n) { return n + 1; }
int times2(int n) { return n * 2; }
int token = 17;
static void done(void) { puts("atexit"); }

static int render(char *out, size n, const char *fmt, ...) {
    __builtin_va_list args;
    __builtin_va_start(args, fmt);
    int len = vsnprintf(out, n, fmt, args);
    __builtin_va_end(args);
    return len;
}

static word bits(double x) {
    union { double f; word u; } v = { x };
    return v.u;
}

static int comparisons;
static int ascending(const void *a, const void *b) {
    /* Grow the guest while the host is sorting it. */
    if (!comparisons++) {
        void *p = malloc(16 * 1024 * 1024);
        if (!p) __builtin_trap();
        free(p);
    }
    int x = *(const int *)a, y = *(const int *)b;
    return (x > y) - (x < y);
}

static int conversions(void) {
    char *end;
    const char *number = " \t-0x1.8p+3xxx";
    if (strtod(number, &end) != -12 || end != number + 11) return 38;
    const char *junk = " +.e9";
    if (strtod(junk, &end) != 0 || end != junk) return 39;
    if (strtod("1.25e+!", &end) != 1.25 || *end != 'e') return 40;
    if (bits(strtod("-0", 0)) != (1ull << 63)) return 41;
    if (strtof("1.0000000596046447753906250000001", 0) != 0x1.000002p0f ||
        strtof("1.000000059604644775390625", 0) != 1) return 42;
    if (bits(strtod("5e-324", 0)) != 1 || *__errno_location() != 34) return 43;
    *__errno_location() = 0;
    if (strtod("0x1p-1074", 0) != 0x1p-1074 || *__errno_location()) return 44;
    if (strtol(" -010!", &end, 0) != -8 || *end != '!' ||
        strtol("0b101", 0, 0) != 5 || strtol("0xFa", 0, 16) != 250) return 45;
    if (strtol(junk, &end, 10) || end != junk) return 46;
    if (strtoull("18446744073709551615*", &end, 10) != ~0ull || *end != '*' ||
        strtoull("-1", 0, 10) != ~0ull || *__errno_location()) return 47;
    if (strtol("-99999999999999999999999!", &end, 10) != -__LONG_MAX__ - 1L ||
        *end != '!' || *__errno_location() != 34) return 48;
    *__errno_location() = 0;
    if (strtol("2147483648", 0, 10) != (sizeof(long) == 4 ? __LONG_MAX__ : 2147483648LL) ||
        *__errno_location() != (sizeof(long) == 4 ? 34 : 0)) return 49;
    if (strcmp("\xff", "\x01") <= 0 || strncmp("abc", "abd", 2)) return 50;
    LongDiv d = ldiv(-19, 7);
    if (d.quot != -2 || d.rem != -5) return 51;
    int a[] = {4, -3, 2, -8, 5, 4, 9, 1};
    qsort(a, 8, sizeof(int), ascending);
    for (int i = 1; i < 8; ++i) if (a[i - 1] > a[i]) return 52;
    int key = 2, missing = 7;
    if (!comparisons || bsearch(&key, a, 8, sizeof(int), ascending) != a + 3 ||
        bsearch(&missing, a, 8, sizeof(int), ascending)) return 53;
    return 0;
}

__attribute__((export_name("main"))) int entry(int argc, char **argv) {
    if (*__errno_location()) return 60;
    char *message = strerror(0);
    if (!message || strcmp(message, "Success")) return 61;
    int result = conversions();
    if (result) return result;
    if (argc != 5 || argv[5] || strlen(argv[1]) != 3 || argv[1][0] != 'a') return 1;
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
    p[0] = p[499999] = 255;
    if (memchr(p + 1, -1, 499998) || memchr(p + 1, 511, 499999) != p + 499999 ||
        memchr(p + 499999, -1, 0) || memchr(p, -1, 500000) != p) return 37;
    free(p);
    if (via_c(inc, 13) != 17) return 13;
    callback f = (callback)dlsym(0, "times2");
    if (!f || f(21) != 42 || (callback)dlsym(0, "times2") != f) return 14;
    if (dlsym(0, "token") != &token) return 15;
    int (*via)(callback, int) = dlsym(0, "via_c");
    if (!via || via(f, 21) != 45) return 16;
    if (dlsym(0, "missing") || !dlerror() || dlerror()) return 17;
    if (atexit(done)) return 18;
    if (open(argv[1], 0) != -1 || *__errno_location() != 13) return 19;
    if (strcmp(strerror(*__errno_location()), "Permission denied") ||
        strcmp(strerror(2), "No such file or directory") ||
        strcmp(strerror(35), "Resource temporarily unavailable") ||
        strcmp(strerror(-42), "Unknown error -42") ||
        strerror(10) != message || strcmp(message, "No child processes") ||
        *__errno_location() != 13) return 57;
    int a = open(argv[2], 2), b = open(argv[2], 0);
    if (a < 0 || b < 0 || lseek(a, -2, 2) != 4) return 20;
    if (lseek(a, 9007199254740992ll, 0) != -1 || *__errno_location() != 84 ||
        lseek(a, 0, 1) != 4) return 58;
    char bytes[3];
    if (read(a, bytes, 2) != 2 || bytes[0] != 'e' || bytes[1] != 'f') return 21;
    if (lseek(b, 0, 1) || lseek(a, -7, 1) != -1 || lseek(a, 0, 1) != 6) return 22;
    if (lseek(a, 2, 0) != 2 || write(a, "XY", 2) != 2 || lseek(a, 0, 1) != 4) return 23;
    if (read(b, bytes, 3) != 3 || bytes[0] != 'a' || bytes[2] != 'X') return 24;
    if (close(b) || close(a) || lseek(a, 0, 0) != -1 || *__errno_location() != 9) return 25;
    int app = open(argv[2], 1 | 8);
    if (app < 0 || lseek(app, 1, 0) != 1 || dprintf(app, "%c", '!') != 1 ||
        lseek(app, 0, 1) != 7 || close(app)) return 26;
    char buf[6] = "abcde";
    if (snprintf(buf, 4, "%s%zu", "x", (size)1234) != 5 ||
        buf[0] != 'x' || buf[1] != '1' || buf[2] != '2' || buf[3] || buf[4] != 'e') return 27;
    if (snprintf(0, 0, "%lld", -9000000000ll) != 11) return 28;
    if (render(buf, sizeof buf, "%c%.*s", 0, 2, "wxyz") != 3 ||
        buf[0] || buf[1] != 'w' || buf[2] != 'x' || buf[3]) return 29;
    if (printf("%ld %s %zu %td %llu %.1f %d\n", -3L, argv[1], (size)41,
               (__PTRDIFF_TYPE__)-13, 10000000007ull, 1.25, 17) < 0) return 30;
    if (memchr(buf, 'x', 3) != &buf[2] || memchr(buf, 'y', 3)) return 31;
    if (getenv("PATH") || setenv("TEST", "a", 1) || setenv("TEST", "b", 0)
        || getenv("TEST")[0] != 'a' || setenv("TEST", "c", 1) || getenv("TEST")[0] != 'c'
        || unsetenv("TEST") || getenv("TEST") || !setenv("BAD=NAME", "", 1)) return 32;
    Time before, after, pause = {0, 1000};
    if (clock_gettime(6, &before) || nanosleep(&pause, 0) || clock_gettime(6, &after) ||
        after.sec < before.sec || (after.sec == before.sec && after.ns < before.ns) ||
        clock_gettime(0, &after) || after.sec <= 0 || !clock_gettime(1, &after)) return 33;
    void *dir = opendir(argv[3]);
    if (!dir) return 34;
    unsigned char *ent = readdir(dir);
    if (!ent || ent[20] != 8 || ent[21] != 'z' || ent[22] || readdir(dir) || closedir(dir)) return 35;
    /* ENOTEMPTY is 39 on Linux, 66 in the guest ABI. */
    if (rmdir(argv[3]) != -1 || *__errno_location() != 66 ||
        strcmp(strerror(66), "Directory not empty")) return 59;
    if (unlink(argv[1]) != -1 || *__errno_location() != 13 || unlink(argv[4])) return 36;
    /* Leave a descriptor for the host to close at exit. */
    if (open(argv[2], 0) < 0) return 37;
    return 0;
}
#endif
