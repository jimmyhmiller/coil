#ifndef COIL_CIMPORT_RECORDS_H
#define COIL_CIMPORT_RECORDS_H
#include <stdint.h>

/* Records whose layout is not their fields one after another. Each is given to Coil by
   value and taken back; cimport_records.c says whether it is what was given. */
typedef struct __attribute__((packed)) { char c; long l; } Pk;
#pragma pack(push, 2)
typedef struct { char c; int i; long l; } Pack2;
#pragma pack(pop)
typedef struct __attribute__((aligned(16))) { long a; } Al16;
typedef struct { char c; Al16 s; } HoldsAl;
typedef struct { char c; __attribute__((aligned(8))) int i; } FieldAl;
typedef int wide_int __attribute__((aligned(16)));
typedef struct { char c; wide_int i; } TypeAl;

/* Bitfields: in one integer; with bits between; in units of two types; in more than one
   integer; beside other fields; of an enum; in a packed struct, held and its own. */
typedef struct { unsigned a : 3, b : 13; int c : 16; } Bits;
typedef struct { unsigned a : 3; unsigned : 0; unsigned b : 5; } Apart;
typedef struct { unsigned a : 3; unsigned : 7; unsigned b : 5; } Between;
typedef struct { uint8_t a : 3; uint32_t b : 20; } Units;
typedef struct { long a : 40; long b : 40; } TwoWords;
typedef struct { int x; unsigned a : 3, b : 5; char t; } Mixed;
enum level { LOW, HIGH = 3 };
typedef struct { enum level l : 2; int rest : 30; } Level;
typedef struct __attribute__((packed)) { char c; Bits s; } HeldBits;
typedef struct __attribute__((packed)) { char c; unsigned a : 3, b : 13, d : 16; } OwnBits;

/* Unions, and members C has no name for. */
typedef union { double d; float v[2]; } Reals;
typedef union { struct { float x, y; } at; float v[2]; } Point;
typedef union { float one; float all[3]; } Three;
typedef struct { double before; union { double d; struct { double x, y; } at; } u; } Apiece;
typedef union { struct { float x, y; } at; int bits; } Punned;
typedef struct { int kind; union { double d; int64_t i; struct { short lo, hi; }; }; } Tagged;
/* Two views of the same bits, as netinet/tcp.h has them. */
typedef struct { uint16_t port; union { struct { uint16_t off : 4, flags : 12; uint16_t win; } a;
    struct { uint16_t : 4, fin : 1, syn : 1, rest : 10; uint32_t more : 9, seq : 23; }; }; } Views;
typedef struct { struct Inside { char c; short s; } in; struct { float x, y; } a, b[1]; } Nested;

typedef float four_floats __attribute__((vector_size(16)));
typedef struct { four_floats v; } Vec;
typedef struct { int n; char tail[]; } Flex;

#define RECORDS(each) each(Pk) each(Pack2) each(Al16) each(HoldsAl) each(FieldAl) each(TypeAl) \
    each(Bits) each(Apart) each(Between) each(Units) each(TwoWords) each(Mixed) each(Level) \
    each(HeldBits) each(OwnBits) each(Reals) each(Point) each(Three) each(Apiece) each(Punned) each(Tagged) each(Views) each(Nested) each(Vec)
#define EACH(R) R give_##R(long before); int same_##R(long before, R r, long after); long layout_##R(void);
RECORDS(EACH)
long flex_total(Flex *f);

/* A field Coil has no type for: the struct has its size, for what points at it, and a
   function that takes one by value is left out. */
typedef struct { char c; long double x; } Unbound;
typedef struct { int n; Unbound u; } HoldsUnbound;
long unbound_by_pointer(Unbound *u);
int unbound_by_value(Unbound u);
HoldsUnbound unbound_held(void);

/* A function with a symbol of its own, given it where it is declared again; and one that
   is not called as C's are. */
#ifdef __APPLE__
#define SYMBOL(name) __asm("_" name)
#else
#define SYMBOL(name) __asm(name)
#endif
int renamed(int);
int renamed(int) SYMBOL("cimport_other_name");
#ifdef __x86_64__
int by_its_own(int a, int b) __attribute__((ms_abi));
#else
int by_its_own(int a, int b) __attribute__((preserve_most));
#endif

#endif
