#!/bin/bash
# Run a command with a ceiling on its memory and time, for sweeps over many
# programs: macOS does not enforce `ulimit -v`, so this watches the command's
# resident memory and stops it past CAP_MB (default 4096) or CAP_SECONDS
# (default 300). Exits as the command does; 137 when it was stopped, with the
# reason on stderr.
# The command is this process (exec): a signal sent to it, as coil's cli.sh
# cancels a check with SIGINT, reaches the command itself, which a wrapper
# standing between could not pass on (a script started in the background
# has SIGINT ignored, and bash cannot trap a signal ignored at its start). A
# watcher started first stops it.
# CAP_ARGV0, when set, is the name the command is run under (its argv[0]),
# for a wrapper that stands in for the command.
# Usage: compiler-tests/capped.sh COMMAND ARGS...
cap_mb=${CAP_MB:-4096}
cap_seconds=${CAP_SECONDS:-300}
pid=$$
# One look at the process table: whether the command still runs (once it
# has exited it is a zombie until its parent reaps it, and a parent reading
# the command's output, as Python's communicate does, reaps it only at end
# of file, which this watcher, holding stderr, would hold off: a zombie
# counts as gone), and the memory of it and every process it started, in
# KB: "RUNNING RSS". One `ps` a look, where a walk of the tree took a pgrep
# and a ps for each process in it, which many watchers on a busy machine
# turned into a storm of them.
look() {
  ps -A -o pid= -o ppid= -o rss= -o stat= 2>/dev/null | awk -v root="$1" '
    { parent[$1] = $2; rss[$1] = $3; state[$1] = $4; pids[NR] = $1 }
    END {
      alive = (root in state) && substr(state[root], 1, 1) != "Z"
      if (!alive) { print 0, 0; exit }
      inside[root] = 1; total = rss[root]; grew = 1
      while (grew) {
        grew = 0
        for (i in pids) { p = pids[i]; if (!(p in inside) && (parent[p] in inside)) { inside[p] = 1; total += rss[p]; grew = 1 } }
      }
      print 1, total
    }'
}
# When the command started: a pid the system gave another process once the
# command is gone is not the command's.
started() { ps -o lstart= -p "$1" 2>/dev/null; }
(
  start=$SECONDS
  born=$(started $pid)
  while :; do
    read -r alive rss <<< "$(look $pid)"
    [ "$alive" = 1 ] || break
    [ "$(started $pid)" = "$born" ] || break
    if [ "$rss" -gt $((cap_mb * 1024)) ]; then
      echo "capped.sh: stopped at $((rss / 1024)) MB (limit $cap_mb MB): $*" >&2
      pkill -9 -P $pid 2>/dev/null; kill -9 $pid 2>/dev/null
      exit 0
    fi
    if [ $((SECONDS - start)) -gt "$cap_seconds" ]; then
      echo "capped.sh: stopped after $cap_seconds s: $*" >&2
      pkill -9 -P $pid 2>/dev/null; kill -9 $pid 2>/dev/null
      exit 0
    fi
    sleep 0.5
  done
) < /dev/null > /dev/null &
if [ -n "$CAP_ARGV0" ]; then
  argv0=$CAP_ARGV0
  unset CAP_ARGV0
  exec -a "$argv0" "$@"
fi
exec "$@"
