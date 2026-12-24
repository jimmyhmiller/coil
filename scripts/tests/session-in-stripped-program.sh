#!/usr/bin/env bash
# A program that hosts a JIT session, whose submission's compile-time code opens a session
# of its own. In the stripped program that one is of the coil.jit unit's library, a second
# compiler in the process: the two share no function of the compiler's, and none of the
# variables its package keeps (own-statics).
#
#   scripts/tests/session-in-stripped-program.sh COIL
#
# The program is run as it was built and stripped. As built, on macOS, it exports the
# compiler's functions, and the session within finds those; stripped, it finds the library's.
set -uo pipefail
COIL=${1:?usage: $0 COIL}
COIL=$(cd "$(dirname "$COIL")" && pwd)/$(basename "$COIL")
export PATH="$(dirname "$COIL"):$PATH"
T=$(mktemp -d "${TMPDIR:-/tmp}/coil-stripped.XXXXXX"); trap 'rm -rf "$T"' EXIT
cat > "$T/host.coil" <<'EOF'
(module host)
(import "coil.alloc" :use [malloc-allocator])
(import "coil.jit" :as jit)
(defn submit [(session (mut jit/JitSession)) (source String) (entry String)] (-> i64)
  (let [status (jit/jit-compile-with-entry! (mut session) source entry)]
    (when (!= status 0) (println "{}" (jit/jit-diagnostic (mut session))))
    (cast i64 status)))
(defn main [] (-> i64)
  (let [(mut session) (jit/jit-session-new (malloc-allocator))]
    (submit (mut session) "(module inner)
(import \"coil.alloc\" :use [malloc-allocator])
(import \"coil.jit\" :as jit)
(defn compiled [(times i64)] (-> i64)
  (let [(mut session) (jit/jit-session-new (malloc-allocator)) (mut done) 0]
    (for [_ (range 0 times)]
      (when (= (jit/jit-compile-with-entry! (mut session) \"\" \"(if (= (+ 40 2) 42) 0 1)\") 0) (set! done (+ done 1))))
    (jit/jit-session-free! (mut session)) done))
(const n (comptime (compiled 3)))" "(if (= inner.n 3) 0 1)")))
EOF
failed=0
"$COIL" build "$T/host.coil" --jit=llvm --backend llvm -o "$T/host" > "$T/build.log" 2>&1 || { cat "$T/build.log"; exit 1; }
cp "$T/host" "$T/stripped"
strip "$T/stripped" 2>/dev/null || { echo "FAIL strip"; exit 1; }
[ "$(uname)" != Darwin ] || codesign -f -s - "$T/stripped" 2>/dev/null || { echo "FAIL codesign"; exit 1; }
# A hang is a failure too: one seen with the two compilers sharing did.
within() { perl -e 'alarm shift; exec @ARGV or die "exec: $!\n"' 180 "$@"; }
# Without a second compiler in the stripped program this would test nothing.
if [ "$(uname)" = Darwin ]; then
  for program in host stripped; do
    exports=$(nm -gU "$T/$program") || { echo "FAIL nm $program"; exit 1; }
    case "$exports" in *__mh_execute_header*) ;; *) echo "FAIL no exports read of $program"; exit 1 ;; esac
    case "$program:$exports" in
      host:*coil.compiler.jit_api.jit-session-new*) echo "ok   host exports the compiler" ;;
      host:*) echo "FAIL host does not export the compiler"; failed=1 ;;
      stripped:*coil.compiler.jit_api.jit-session-new*) echo "FAIL stripped still exports the compiler"; failed=1 ;;
      *) echo "ok   stripped does not" ;;
    esac
  done
fi
for program in host stripped; do
  for round in 1 2 3; do
    out=$(cd "$T" && within "./$program" 2>&1); rc=$?
    if [ "$rc" = 0 ]; then echo "ok   $program, run $round"
    else echo "FAIL $program, run $round: exit $rc"; printf '%s\n' "$out" | tail -20; failed=1; fi
  done
done
exit "$failed"
