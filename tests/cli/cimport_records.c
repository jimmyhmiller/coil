#include "cimport_records.h"

static Pk of_Pk(void) { return (Pk){1, 200000000007}; }
static Pack2 of_Pack2(void) { return (Pack2){2, 300003, 400000000009}; }
static Al16 of_Al16(void) { return (Al16){500000000011}; }
static HoldsAl of_HoldsAl(void) { return (HoldsAl){3, {600000000013}}; }
static FieldAl of_FieldAl(void) { return (FieldAl){4, 700017}; }
static TypeAl of_TypeAl(void) { return (TypeAl){5, 800019}; }
static Bits of_Bits(void) { return (Bits){6, 8000, -1234}; }
static Apart of_Apart(void) { return (Apart){7, 21}; }
static Between of_Between(void) { return (Between){5, 22}; }
static Units of_Units(void) { return (Units){4, 987654}; }
static TwoWords of_TwoWords(void) { return (TwoWords){-300000000023, 400000000029}; }
static Mixed of_Mixed(void) { return (Mixed){900031, 5, 23, 77}; }
static Level of_Level(void) { return (Level){HIGH, -45}; }
static HeldBits of_HeldBits(void) { return (HeldBits){8, {3, 7001, -4321}}; }
static OwnBits of_OwnBits(void) { return (OwnBits){9, 2, 6007, 54321}; }
static Reals of_Reals(void) { return (Reals){.v = {1.5f, 2.5f}}; }
static Point of_Point(void) { return (Point){.at = {3.5f, 4.5f}}; }
static Three of_Three(void) { return (Three){.all = {1.25f, 2.25f, 3.25f}}; }
static Apiece of_Apiece(void) { Apiece a = {.before = 4.25}; a.u.at.x = 5.25; a.u.at.y = 6.25; return a; }
static Punned of_Punned(void) { return (Punned){.at = {7.25f, 8.25f}}; }
static Tagged of_Tagged(void) { return (Tagged){.kind = 10, .i = 0x7000600050004}; }
static Views of_Views(void) { Views v = {.port = 8080}; v.fin = 1; v.syn = 0; v.rest = 1000; v.more = 300; v.seq = 4000000; return v; }
static Nested of_Nested(void) { return (Nested){{11, 1200}, {5.5f, 6.5f}, {{7.5f, 8.5f}}}; }
static Vec of_Vec(void) { return (Vec){{9.5f, 10.5f, 11.5f, 12.5f}}; }

static int eq_Pk(Pk a, Pk b) { return a.c == b.c && a.l == b.l; }
static int eq_Pack2(Pack2 a, Pack2 b) { return a.c == b.c && a.i == b.i && a.l == b.l; }
static int eq_Al16(Al16 a, Al16 b) { return a.a == b.a; }
static int eq_HoldsAl(HoldsAl a, HoldsAl b) { return a.c == b.c && a.s.a == b.s.a; }
static int eq_FieldAl(FieldAl a, FieldAl b) { return a.c == b.c && a.i == b.i; }
static int eq_TypeAl(TypeAl a, TypeAl b) { return a.c == b.c && a.i == b.i; }
static int eq_Bits(Bits a, Bits b) { return a.a == b.a && a.b == b.b && a.c == b.c; }
static int eq_Apart(Apart a, Apart b) { return a.a == b.a && a.b == b.b; }
static int eq_Between(Between a, Between b) { return a.a == b.a && a.b == b.b; }
static int eq_Units(Units a, Units b) { return a.a == b.a && a.b == b.b; }
static int eq_TwoWords(TwoWords a, TwoWords b) { return a.a == b.a && a.b == b.b; }
static int eq_Mixed(Mixed a, Mixed b) { return a.x == b.x && a.a == b.a && a.b == b.b && a.t == b.t; }
static int eq_Level(Level a, Level b) { return a.l == b.l && a.rest == b.rest; }
static int eq_HeldBits(HeldBits a, HeldBits b) { return a.c == b.c && eq_Bits(a.s, b.s); }
static int eq_OwnBits(OwnBits a, OwnBits b) { return a.c == b.c && a.a == b.a && a.b == b.b && a.d == b.d; }
static int eq_Reals(Reals a, Reals b) { return a.v[0] == b.v[0] && a.v[1] == b.v[1]; }
static int eq_Point(Point a, Point b) { return a.v[0] == b.v[0] && a.v[1] == b.v[1]; }
static int eq_Three(Three a, Three b) { return a.all[0] == b.all[0] && a.all[1] == b.all[1] && a.all[2] == b.all[2]; }
static int eq_Apiece(Apiece a, Apiece b) { return a.before == b.before && a.u.at.x == b.u.at.x && a.u.at.y == b.u.at.y; }
static int eq_Punned(Punned a, Punned b) { return a.at.x == b.at.x && a.at.y == b.at.y; }
static int eq_Tagged(Tagged a, Tagged b) { return a.kind == b.kind && a.i == b.i; }
static int eq_Views(Views a, Views b) { return a.port == b.port && a.fin == b.fin && a.syn == b.syn && a.rest == b.rest && a.more == b.more && a.seq == b.seq; }
static int eq_Nested(Nested a, Nested b) { return a.in.c == b.in.c && a.in.s == b.in.s && a.a.x == b.a.x && a.a.y == b.a.y && a.b[0].x == b.b[0].x && a.b[0].y == b.b[0].y; }
static int eq_Vec(Vec a, Vec b) { return a.v[0] == b.v[0] && a.v[1] == b.v[1] && a.v[2] == b.v[2] && a.v[3] == b.v[3]; }

#undef EACH
#define EACH(R) \
    R give_##R(long before) { (void)before; return of_##R(); } \
    int same_##R(long before, R r, long after) { return before == 71 && after == 73 && eq_##R(r, of_##R()); } \
    long layout_##R(void) { return sizeof(R) * 1000 + _Alignof(R); }
RECORDS(EACH)
long flex_total(Flex *f) { long t = 0; for (int i = 0; i < f->n; i++) t += f->tail[i]; return t; }
long unbound_by_pointer(Unbound *u) { return sizeof *u; }
int unbound_by_value(Unbound u) { return u.c; }
int renamed(int n) { return n + 1; }
HoldsUnbound unbound_held(void) { return (HoldsUnbound){0}; }
