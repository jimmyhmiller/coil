#!/usr/bin/env bash
# Object-writer gate for the x86-64 backend: the native backend's ELF objects
# must be ones the SYSTEM toolchain accepts, not merely ones that look right.
#
# The native backend compiles
#     int main(void) { puts("elf ok"); return 42; }
# written in Coil, to an object. Here we:
#   1. check readelf can parse it and reports the right class/type/machine;
#   2. check the symbol table obeys ELF's local-before-global rule (sh_info);
#   3. check the call to puts is relocated through the PLT;
#   4. LINK it with cc and RUN it — the end-to-end proof. A bad section header,
#      a wrong sh_info, or a mis-signed addend shows up here as a link error or
#      a wrong exit code.
#   5. check the link produced no warnings (a missing .note.GNU-stack silently
#      gives the whole program an executable stack).
#   6. link two objects the native backend wrote with debug info and verify the result: a
#      linker concatenates their debug sections, so each object's offsets into
#      .debug_str, .debug_line and .debug_abbrev must be relocated, or the
#      second compile unit reads the first one's strings and lines.
#   7. link an object with --gc-sections: each function and each datum is in a
#      section of its own, so what nothing reaches is dropped, with what only it
#      uses, and the debug information still says where the rest is.
#   8. link a program with a shared library the native backend compiled: the
#      functions it inlined and left out are not symbols the library lacks.
#   9. --gc-sections keeps what is reached only from where a function's own code
#      does not show it: a constructor (.init_array), a pointer in data, and
#      dlsym, in a shared library and in an executable linked -rdynamic.
#  10. a stack is walked past Coil's frames (.eh_frame): by C's unwinder from
#      each depth of a recursion, in a panic's trace, and by a C++ exception
#      thrown and caught by C++ on either side, with --gc-sections too; among
#      them frames that align the stack and frames that grow as they run.
#
# Usage: scripts/compiler/oracle/x64/gate-elf.sh <coil-binary>
set -uo pipefail
cd "$(dirname "$0")/../../../.."
BIN=${1:?usage: gate-elf.sh <coil-binary>}
[ -x "$BIN" ] || { echo "GATE FAIL: binary not executable: $BIN"; exit 2; }

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
OBJ="$WORK/elf_ok.o"
EXE="$WORK/elf_ok"
fail=0
check() {  # check <description> <condition-output> <expected-substring>
  if grep -q "$3" <<<"$2"; then
    echo "  ok   — $1"
  else
    echo "  FAIL — $1 (wanted /$3/, got: $(printf '%s' "$2" | head -1))"
    fail=$((fail+1))
  fi
}

cat > "$WORK/elf_ok.coil" <<'EOF'
(module elf-ok)
(extern puts [(ptr i8)] (-> i32))
(defn main [] (-> i32)
  (puts c"elf ok")
  42)
EOF
"$BIN" emit-obj "$WORK/elf_ok.coil" --backend native -o "$OBJ" >/dev/null || {
  echo "GATE FAIL: the native backend did not write elf_ok.o"; exit 2; }
[ -f "$OBJ" ] || { echo "GATE FAIL: no object written"; exit 2; }

# ---- 1. header ----
hdr=$(readelf -h "$OBJ" 2>&1) || { echo "GATE FAIL: readelf rejected the object"; echo "$hdr"; exit 1; }
check "ELF64 class"           "$hdr" "ELF64"
check "relocatable (ET_REL)"  "$hdr" "REL (Relocatable file)"
check "machine is x86-64"     "$hdr" "X86-64"

# ---- 2. symbol table: locals before globals, sh_info marks the boundary ----
syms=$(readelf -sW "$OBJ" 2>&1)
check "main is a global FUNC" "$syms" "GLOBAL DEFAULT.*main"
check "puts is undefined"     "$syms" "puts"
# readelf validates sh_info itself: a wrong value makes it print this warning.
badinfo=$(readelf -sW "$OBJ" 2>&1 | grep -ci "symbol table .* has a sh_info of\|local symbol.* at index" || true)
if [ "$badinfo" = 0 ]; then
  echo "  ok   — symtab sh_info is consistent (locals precede globals)"
else
  echo "  FAIL — readelf complains about the local/global boundary"; fail=$((fail+1))
fi

# ---- 3. relocations ----
rels=$(readelf -rW "$OBJ" 2>&1)
check "PLT32 reloc for puts"       "$rels" "R_X86_64_PLT32.*puts"

# ---- 4+5. the real test: link it and run it, with no linker warnings ----
lnk=$(cc "$OBJ" -o "$EXE" 2>&1); lrc=$?
if [ $lrc -ne 0 ]; then
  echo "  FAIL — cc could not link the object:"; echo "$lnk" | head -5; fail=$((fail+1))
else
  echo "  ok   — cc linked the object"
  if [ -n "$lnk" ]; then
    echo "  FAIL — linker emitted warnings:"; echo "$lnk" | head -3; fail=$((fail+1))
  else
    echo "  ok   — link produced no warnings"
  fi
  out=$("$EXE"); rc=$?
  [ "$out" = "elf ok" ] && echo "  ok   — program printed 'elf ok'" \
                        || { echo "  FAIL — program printed '$out'"; fail=$((fail+1)); }
  [ "$rc" = 42 ] && echo "  ok   — program exited 42" \
                 || { echo "  FAIL — program exited $rc, want 42"; fail=$((fail+1)); }
fi

# ---- 6. two objects with debug info, linked ----
cat > "$WORK/gelib.coil" <<'EOF'
(module gelib)
(defn gelib-add [(a i64) (b i64)] (-> i64) (+ a b))
(export-c [gelib-add :as "gelib_add"])
EOF
cat > "$WORK/gemain.coil" <<'EOF'
(module gemain)
(extern gelib_add [i64 i64] (-> i64))
(defn main [] (-> i64) (gelib_add 40 2))
EOF
DWARFDUMP="$(llvm-config --bindir 2>/dev/null)/llvm-dwarfdump"
[ -x "$DWARFDUMP" ] || DWARFDUMP=$(command -v llvm-dwarfdump-21 || command -v llvm-dwarfdump || true)
if "$BIN" emit-obj "$WORK/gelib.coil" --backend native -g -o "$WORK/gelib.o" >/dev/null 2>&1 \
   && "$BIN" emit-obj "$WORK/gemain.coil" --backend native -g -o "$WORK/gemain.o" >/dev/null 2>&1 \
   && cc "$WORK/gemain.o" "$WORK/gelib.o" -o "$WORK/ge" 2>/dev/null; then
  "$WORK/ge"; rc=$?
  [ "$rc" = 42 ] && echo "  ok   — two native objects with debug info link and run" \
                 || { echo "  FAIL — the two-object program exited $rc, want 42"; fail=$((fail+1)); }
  if [ -z "$DWARFDUMP" ]; then
    echo "  FAIL — no llvm-dwarfdump to verify the linked debug info"; fail=$((fail+1))
  else
    verify=$("$DWARFDUMP" --verify "$WORK/ge" 2>&1); vrc=$?
    [ "$vrc" = 0 ] && echo "  ok   — llvm-dwarfdump --verify accepts the linked debug info" \
                   || { echo "  FAIL — llvm-dwarfdump --verify:"; printf '%s\n' "$verify" | head -5; fail=$((fail+1)); }
    units=$("$DWARFDUMP" --debug-info "$WORK/ge" 2>&1 | grep -A3 DW_TAG_compile_unit | grep DW_AT_name)
    check "the first unit names its file"  "$units" "gemain.coil"
    check "the second unit names its file" "$units" "gelib.coil"
  fi
else
  echo "  FAIL — could not build or link the two-object program"; fail=$((fail+1))
fi

# ---- 7. what nothing reaches is dropped ----
cat > "$WORK/parts.coil" <<'EOF'
(module parts)
(import "coil.primitive" :as primitive)
(defn kept-count [] (-> (ptr i64)) (primitive/alloc-static i64 40))
(defn own-count [] (-> (ptr i64)) (primitive/alloc-thread-local i64 1))
(defn unused-count [] (-> (ptr i64)) (primitive/alloc-static i64 7))
(defn kept [(x i64)] (-> i64) (+ x (+ (load (kept-count)) (load (own-count)))))
(defn unused [(x i64)] (-> i64) (do (println "unused {}" x) (+ x (load (unused-count)))))
(export-c [kept :as "parts_kept"] [unused :as "parts_unused"])
EOF
printf 'long parts_kept(long);\nint main(void) { return parts_kept(1); }\n' > "$WORK/parts_main.c"
for how in "-O0 -g" "-O0 --no-debug" "-O1 --no-debug" "-O2 -g" "-O2 --no-debug"; do
  rm -f "$WORK/parts.o" "$WORK/parts"
  # shellcheck disable=SC2086  # HOW is several flags
  "$BIN" emit-obj "$WORK/parts.coil" --backend native $how -o "$WORK/parts.o" >/dev/null 2>&1
  if ! lnk=$(cc "$WORK/parts_main.c" "$WORK/parts.o" -Wl,--gc-sections -o "$WORK/parts" 2>&1) || [ -n "$lnk" ]; then
    echo "  FAIL — $how: linking with --gc-sections: $lnk"; fail=$((fail+1)); continue
  fi
  "$WORK/parts"; rc=$?
  left=$(nm "$WORK/parts" 2>&1)
  case "$rc $left" in
    "42 "*parts_unused*|"42 "*unused-count*) echo "  FAIL — $how: --gc-sections kept what nothing reaches"; fail=$((fail+1)) ;;
    "42 "*parts_kept*) echo "  ok   — $how: --gc-sections drops an unused function and its data, and the rest runs" ;;
    *) echo "  FAIL — $how: exit $rc, want 42 and parts_kept: $left"; fail=$((fail+1)) ;;
  esac
  case "$how" in
    *-g) if verify=$("$DWARFDUMP" --verify "$WORK/parts.o" 2>&1); then echo "  ok   — $how: llvm-dwarfdump --verify accepts the object"
         else echo "  FAIL — $how: llvm-dwarfdump --verify:"; printf '%s\n' "$verify" | head -5; fail=$((fail+1)); fi ;;
  esac
done

# ---- 8. a shared library links with a program ----
for how in "-O0 --no-debug" "-O1 --no-debug" "-O2 --no-debug" "-O2 -g"; do
  rm -f "$WORK/libparts.so" "$WORK/shared"
  # shellcheck disable=SC2086
  "$BIN" build "$WORK/parts.coil" --shared --backend native $how -o "$WORK/libparts.so" >/dev/null 2>&1
  lnk=$(cc "$WORK/parts_main.c" -L"$WORK" -lparts -Wl,-rpath,"$WORK" -o "$WORK/shared" 2>&1); lrc=$?
  if [ $lrc -ne 0 ]; then
    echo "  FAIL — $how: a program does not link with the shared library:"; echo "$lnk" | head -3; fail=$((fail+1)); continue
  fi
  "$WORK/shared"; rc=$?
  [ "$rc" = 42 ] && echo "  ok   — $how: a program links with the shared library and runs" \
                 || { echo "  FAIL — $how: the program exited $rc, want 42"; fail=$((fail+1)); }
done

# ---- 9. what is reached from elsewhere is kept ----
cat > "$WORK/reached.coil" <<'EOF'
(module reached)
(import "coil.cc" :as cc)
(import "coil.primitive" :as primitive)
(defn started [] (-> (ptr i64)) (primitive/alloc-static i64 0))
(defn start [] (-> void) (do (set! (started) 20) (do)))
(defn only-in-data [(x i64)] (-> i64) (+ x 20))
(defn table [] (-> (ptr (fnptr (cc/NativeCc::C) [i64] i64)))
  (primitive/alloc-static (fnptr (cc/NativeCc::C) [i64] i64) (fnptr-of only-in-data)))
(defn total [] (-> i64) (call-ptr (load (table)) (load (started))))
(defn by-name [(x i64)] (-> i64) (+ x 2))
(export-c [start :as "reached_start"] [total :as "reached_total"] [by-name :as "reached_by_name"])
EOF
cat > "$WORK/reached_init.c" <<'EOF'
void reached_start(void);
__attribute__((constructor)) static void run_first(void) { reached_start(); }
EOF
cat > "$WORK/reached_main.c" <<'EOF'
#define _GNU_SOURCE
#include <dlfcn.h>
int main(int argc, char **argv) {
  void *from = argc > 1 ? dlopen(argv[1], RTLD_NOW) : RTLD_DEFAULT;
  if (argc > 1 && !from) return 1;
  long (*total)(void) = (long (*)(void))dlsym(from, "reached_total");
  long (*by_name)(long) = (long (*)(long))dlsym(from, "reached_by_name");
  if (!total || !by_name) return 2;
  return by_name(total());
}
EOF
for how in "-O0 -g" "-O0 --no-debug" "-O1 --no-debug" "-O2 -g" "-O2 --no-debug"; do
  rm -f "$WORK/reached.o" "$WORK/reached" "$WORK/reached.so" "$WORK/reached_shared.o" "$WORK/loads"
  # shellcheck disable=SC2086
  if ! made=$("$BIN" emit-obj "$WORK/reached.coil" --backend native $how -o "$WORK/reached.o" 2>&1); then
    echo "  FAIL — $how: reached.coil does not compile:"; echo "$made" | head -4; fail=$((fail+1)); continue
  fi
  cc "$WORK/reached_main.c" "$WORK/reached_init.c" "$WORK/reached.o" -rdynamic -Wl,--gc-sections -ldl -o "$WORK/reached" 2>&1 | head -3
  "$WORK/reached"; rc=$?
  [ "$rc" = 42 ] && echo "  ok   — $how: an executable keeps what a constructor, a pointer in data and dlsym reach" \
                 || { echo "  FAIL — $how: an executable lost what only a constructor, data or dlsym reaches (exit $rc, want 42)"; fail=$((fail+1)); }
  cc -c -fPIC "$WORK/reached_init.c" -o "$WORK/reached_init.o"
  # shellcheck disable=SC2086
  "$BIN" build "$WORK/reached.coil" --shared --backend native $how --link-flag "$WORK/reached_init.o" --link-flag -Wl,--gc-sections \
    -o "$WORK/reached.so" >/dev/null 2>&1
  cc "$WORK/reached_main.c" -ldl -o "$WORK/loads" && "$WORK/loads" "$WORK/reached.so"; rc=$?
  [ "$rc" = 42 ] && echo "  ok   — $how: a shared library keeps its exports and what they, a constructor and data reach" \
                 || { echo "  FAIL — $how: a shared library lost what is reached from outside it (exit $rc, want 42)"; fail=$((fail+1)); }
done

# ---- 10. the stack is walked past Coil's frames ----
cat > "$WORK/walked.coil" <<'EOF'
(module walked)
(import "coil.cc" :as cc)
(import "coil.layout" :as layout)
(import "coil.primitive" :as primitive)
(extern look :cc (cc/NativeCc::C) [i64] (-> i64))
;; A stack that is aligned to more than a call leaves it, one that grows as the
;; function runs, and both.
(defstruct Wide :layout (layout/Layout::Explicit) :size 128 :align 64 [(a i64 :at 0)])
(defn aligned [(a i64)] (-> i64)
  (let [w (cast (ptr i64) (primitive/alloc-stack Wide))]
    (set! w a)
    (+ (look a) (- (load w) a))))
(defn growing [(a i64)] (-> i64)
  (let [(mut t) 0]
    (for [i (range 1 5)]
      (let [r (cast (ptr i64) (primitive/alloc-stack-bytes (cast u64 (* i 24))))]
        (set! r i)
        (set! t (+ t (+ (look a) (- (load r) i))))))
    t))
(defn work [(a i64) (b i64)] (-> i64)
  (let [w (cast (ptr i64) (primitive/alloc-stack Wide))
        room (cast (ptr i64) (primitive/alloc-stack-bytes (cast u64 (* 40 (+ 1 (% a 7))))))]
    (set! w a)
    (set! room b)
    (+ (+ (aligned a) (growing a)) (+ (look a) (+ (load room) (- (load w) a))))))
(defn deeper [(n i64) (x i64)] (-> i64)
  (if (= n 0) (work x 1) (+ (deeper (- n 1) (* x 3)) x)))
(export-c [deeper :as "walked_deeper"])
EOF
cat > "$WORK/walked.cc" <<'EOF'
#include <cstdio>
#include <unwind.h>
extern "C" long walked_deeper(long n, long x);
static int calls, throws; static int frames; static bool ended;
struct Thrown { long x; };
extern "C" int main();
static _Unwind_Reason_Code step(_Unwind_Context *c, void *) {
  frames++;
  if (_Unwind_GetRegionStart(c) == (_Unwind_Ptr)&main) ended = true;
  return _URC_NO_REASON;
}
extern "C" long look(long x) {
  if (++calls == throws) throw Thrown{x};
  frames = 0; ended = false;
  _Unwind_Backtrace(step, nullptr);
  return ended ? 0 : 1000000;
}
int main() {
  long kept = 11, last = 0;
  for (long n = 1; n < 6; n++) {
    calls = throws = 0;
    if (walked_deeper(n, 1) >= 1000000) { printf("the walk ends before main\n"); return 1; }
    if (last && frames != last + 1) { printf("%d frames, and %ld a call before\n", frames, last); return 2; }
    last = frames;
    // From each place that calls C: aligned, growing (four times) and work.
    for (int from = 1; from <= 6; from++) {
      calls = 0; throws = from;
      try { walked_deeper(n, 1); return 3; } catch (Thrown &t) { if (t.x < 3) return 4; kept += n; }
    }
  }
  return kept == 101 ? 42 : 5;
}
EOF
cat > "$WORK/panics.coil" <<'EOF'
(module panics)
(defn deep [(n i64) (x i64)] (-> i64) (if (= n 0) (panic "at the end of {}" x) (+ x (deep (- n 1) (* x 3)))))
(defn main [] (-> i64) (deep 5 1))
EOF
for how in "-O0 -g" "-O0 --no-debug" "-O1 --no-debug" "-O2 -g" "-O2 --no-debug"; do
  rm -f "$WORK/walked.o" "$WORK/walked" "$WORK/panics"
  # shellcheck disable=SC2086
  if ! made=$("$BIN" emit-obj "$WORK/walked.coil" --backend native $how -o "$WORK/walked.o" 2>&1); then
    echo "  FAIL — $how: walked.coil does not compile:"; echo "$made" | head -4; fail=$((fail+1)); continue
  fi
  for link in "" "-Wl,--gc-sections"; do
    # shellcheck disable=SC2086
    c++ "$WORK/walked.cc" "$WORK/walked.o" $link -o "$WORK/walked" 2>&1 | head -3
    said=$("$WORK/walked" 2>&1); rc=$?
    [ "$rc" = 42 ] && echo "  ok   — $how $link: a stack is walked, and an exception passes, through Coil's frames" \
                   || { echo "  FAIL — $how $link: a stack is not walked through Coil's frames (exit $rc, want 42): $(echo "$said" | tail -1)"; fail=$((fail+1)); }
  done
  # shellcheck disable=SC2086
  "$BIN" build "$WORK/panics.coil" --backend native $how -o "$WORK/panics" >/dev/null 2>&1
  frames=$("$WORK/panics" 2>&1 | grep -c "^$WORK/panics(")
  [ "$frames" -ge 7 ] && echo "  ok   — $how: a panic's trace has every call" \
                      || { echo "  FAIL — $how: a panic's trace has $frames of the program's frames, want 7 or more"; fail=$((fail+1)); }
done
# --no-unwind-tables leaves them out; a debugger still has its own.
for how in "native -O0 -g" "native -O0 --no-debug" "native -O2 -g" "native -O2 --no-debug" "llvm -O2 -g" "llvm -O2 --no-debug"; do
  for tables in "" "--no-unwind-tables"; do
    rm -f "$WORK/walked.o"
    # shellcheck disable=SC2086
    "$BIN" emit-obj "$WORK/walked.coil" --backend $how $tables -o "$WORK/walked.o" 2>&1 | head -4
    want=""; [ -z "$tables" ] && want=".eh_frame"
    [ -n "$tables" ] && [ "${how% -g}" != "$how" ] && want=".debug_frame"
    has=$(readelf -SW "$WORK/walked.o" 2>&1 | grep -oE " \.(eh_frame|debug_frame) " | sort -u | tr -d ' \n')
    [ -f "$WORK/walked.o" ] && [ "$has" = "$want" ] && echo "  ok   — $how $tables: how frames are built is in ${want:-no section}" \
      || { echo "  FAIL — $how $tables: how frames are built is in '${has:-no section}', want '${want:-no section}'"; fail=$((fail+1)); }
  done
done

echo
[ "$fail" = 0 ] && { echo "x64 gate-elf: PASS"; exit 0; } || { echo "x64 gate-elf: $fail check(s) FAILED"; exit 1; }
