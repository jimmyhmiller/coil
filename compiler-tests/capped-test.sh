#!/bin/bash
# capped.sh: what it stops, what it says, how soon it is gone, and what the
# command it runs sees. Linux's reading is tried on a made-up /proc as well.
# Usage: compiler-tests/capped-test.sh [CAPPED]   (default: capped.sh beside this)
here=$(cd "$(dirname "$0")" && pwd)
cap=${1:-$here/capped.sh}
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
passed=0 failed=0
# What bash says of a command that was killed is no news here.
exec 2> "$tmp/notices"
check() { # WHAT GOT WANTED (a pattern)
  # shellcheck disable=SC2254
  case "$2" in $3) passed=$((passed + 1)) ;; *) failed=$((failed + 1)); echo "FAIL $1: got '$2', not '$3'" ;; esac
}
ms() { perl -MTime::HiRes=time -e 'printf "%d", time * 1000'; }
under() { [ "$1" -lt "$2" ] && echo yes || echo "no, $1"; }
alive() { kill -0 "$1" 2> /dev/null && echo alive || echo gone; }
# The watcher of the command PID, and the watcher's reader.
watcher_of() { pgrep -P "$1" perl | head -1; }

# As the command does.
out=$("$cap" bash -c 'echo out; echo err >&2; exit 7' 2> "$tmp/err"); check "status" "$?" 7
check "stdout" "$out" out; check "stderr" "$(cat "$tmp/err")" err
"$cap" nothing-of-this-name 2> /dev/null; check "no such command" "$?" 127
check "argv[0]" "$(CAP_ARGV0=other "$cap" bash -c 'echo $0')" other
check "the environment" "$(CAP_ARGV0=x PERL5OPT=-w "$cap" env | grep -c -e '^CAP_ARGV0' -e '^PERL5OPT=-w$')" 1
check "stdin" "$(echo given | "$cap" cat)" given

# One that exits at once is waited for no longer than it runs, by one who reads to the end of its output.
t=$(ms); for _ in 1 2 3 4 5 6 7 8 9 10; do "$cap" true 2>&1 | cat; done; t=$(($(ms) - t))
check "ten that exit at once, read to the end in under 2 s" "$(under $t 2000)" yes
t=$(ms); "$cap" sleep 1 2>&1 | cat; t=$(($(ms) - t))
check "one of a second, read to the end in under 1.4 s" "$(under $t 1400)" yes
# Nor does the watcher hold anything else of the caller's.
t=$(ms); { "$cap" sleep 1 2> /dev/null 7>&1 > /dev/null; } | cat; t=$(($(ms) - t))
check "another descriptor, in under 1.4 s" "$(under $t 1400)" yes

# Too much memory, its own and a child's of a child.
hog='$x = "a" x (300 << 20); $x .= "b"; sleep 20'
CAP_MB=100 "$cap" perl -e "$hog" 2> "$tmp/err"; check "its own memory" "$?" 137
check "its own memory, said" "$(cat "$tmp/err")" "capped.sh: stopped at * MB (limit 100 MB): perl -e *"
t=$(ms)
CAP_MB=100 "$cap" bash -c 'perl -e "$1" & echo $! > "$2"; wait; echo after' - "$hog" "$tmp/pid" 2> "$tmp/err" > "$tmp/out"
check "a child's memory" "$?" 137; check "nothing after" "$(cat "$tmp/out")" ""
check "a child's memory, said" "$(cat "$tmp/err")" "capped.sh: stopped at * MB (limit 100 MB): bash -c *"
check "soon" "$(under $(($(ms) - t)) 8000)" yes
sleep 0.3; check "the child is stopped too" "$(alive "$(cat "$tmp/pid")")" gone
CAP_MB=100 "$cap" bash -c 'bash -c "perl -e \"\$1\" & echo \$! > \$2; wait" - "$1" "$2"; true' - "$hog" "$tmp/pid" 2> /dev/null
check "a child's child's memory" "$?" 137; sleep 0.3; check "and it is stopped" "$(alive "$(cat "$tmp/pid")")" gone

# Too long.
CAP_SECONDS=1 "$cap" sleep 20 2> "$tmp/err"; check "too long" "$?" 137
check "too long, said" "$(cat "$tmp/err")" "capped.sh: stopped after 1 s: sleep 20"

# The reading hangs, or whatever reads is gone: stopped all the same, and its child.
for how in STOP KILL; do
  CAP_BLIND=2 "$cap" bash -c 'sleep 30 & echo $! > "$1"; wait' - "$tmp/pid" 2> "$tmp/err" & p=$!
  sleep 1; w=$(watcher_of $p); r=$(pgrep -P "$w"); t=$(ms)
  kill -$how "$r"; wait $p 2> /dev/null; check "reading hangs ($how)" "$?" 137
  check "reading hangs ($how), in under 6 s" "$(under $(($(ms) - t)) 6000)" yes
  check "reading hangs ($how), said" "$(cat "$tmp/err")" "capped.sh: stopped as for 2 s it could not be found out how much memory it uses: bash -c *"
  sleep 0.3; check "reading hangs ($how), the child" "$(alive "$(cat "$tmp/pid")")" gone
  check "reading hangs ($how), the reader" "$(alive "$r")" gone
done
CAP_BLIND=2 "$cap" sleep 5; check "reading that does not hang stops nothing" "$?" 0

# Signals reach the command, started in the background as well; and end the watcher's work with it.
"$cap" bash -c 'trap "echo got; exit 5" TERM; echo up; while :; do sleep 0.1; done' > "$tmp/out" & p=$!
sleep 1; w=$(watcher_of $p); kill -TERM $p; wait $p; check "a signal" "$? $(tr '\n' ' ' < "$tmp/out")" "5 up got "
sleep 0.3; check "the watcher is gone" "$(alive "$w")" gone
# SIGINT as cli.sh sends it to a check it cancels: from a parent that does not ignore it.
check "an interrupt" "$(perl -e '$p = fork; if (!$p) { exec @ARGV } sleep 1; kill "INT", $p; waitpid $p, 0; print $? >> 8' \
  "$cap" perl -e '$SIG{INT} = sub { exit 9 }; sleep 1 for 1 .. 10')" 9
# One meant for all of them does not end the watcher before the command.
CAP_SECONDS=3 "$cap" bash -c 'trap "" TERM; while :; do sleep 0.1; done' 2> /dev/null & p=$!
sleep 1; kill -TERM "$(watcher_of $p)"; wait $p 2> /dev/null; check "the watcher outlives a signal" "$?" 137

# A command that has exited and that its parent takes no note of is gone to the watcher.
perl -e '$p = fork; if (!$p) { exec @ARGV } print "$p\n"; $| = 1; sleep 3' "$cap" sleep 1 > "$tmp/zombie" & z=$!
sleep 0.6; w=$(pgrep -f "^/usr/bin/perl -e .* sleep 1$" | head -1); sleep 1.2
[ -z "$w" ] && w=none
check "a zombie is not watched" "$([ "$w" = none ] && echo unknown || alive "$w")" gone; wait $z

# No perl, no command.
sed "s|^perl=.*|perl=$tmp/no-perl|; s|command -v perl|false|" "$cap" > "$tmp/noperl.sh"
check "no perl: not run" "$(bash "$tmp/noperl.sh" echo ran 2> /dev/null)" ""

# /proc, made up: the command's memory, a child's, and its child's, 60 MB each, and a thread's child.
if [ "$(uname)" = Darwin ]; then
  fake() { # LIST: whether the kernel lists children
    rm -rf "$tmp/proc"; mkdir -p "$tmp/proc"
    one() { # PID PARENT KB CHILDREN
      mkdir -p "$tmp/proc/$1/task/$1"
      printf 'Name:\tx\nState:\tS (sleeping)\nVmRSS:\t   %d kB\n' "$3" > "$tmp/proc/$1/status"
      echo "$1 (a (b) c) S $2 1 1 0" > "$tmp/proc/$1/stat"
      [ "$list" = yes ] && echo "$4" > "$tmp/proc/$1/task/$1/children"; true
    }
    list=$1; one "$p" 1 60000 "999001 "; one 999001 "$p" 60000 "999002 "; one 999002 999001 "$2" ""
  }
  for list in yes no; do
    CAP_PROC=$tmp/proc CAP_MB=150 CAP_BLIND=30 "$cap" sleep 6 2> "$tmp/err" & p=$!
    fake $list 20000; sleep 1; check "/proc (children listed: $list), under" "$(alive $p)" alive
    fake $list 60000; wait $p 2> /dev/null
    check "/proc (children listed: $list), over" "$? $(cat "$tmp/err")" "137 capped.sh: stopped at 175 MB (limit 150 MB): sleep 6"
  done
  CAP_PROC=$tmp/none CAP_BLIND=1 "$cap" sleep 8 2> /dev/null; check "no /proc" "$?" 137
fi
echo "capped: $passed passed, $failed failed"
[ $failed = 0 ]
