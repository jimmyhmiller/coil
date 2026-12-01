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
# Whether the command still runs. Once it has exited it is a zombie until
# its parent reaps it, and a parent reading the command's output (Python's
# communicate) reaps it only at end of file, which this watcher, holding
# stderr, would hold off: a zombie counts as gone.
running() {
  local state
  state=$(ps -o stat= -p "$1" 2>/dev/null) && [ -n "$state" ] && [ "${state#Z}" = "$state" ]
}
# The memory of the command and every process it started, in KB.
tree_rss() {
  local total=0 p
  for p in $(pgrep -P "$1") ; do total=$((total + $(tree_rss "$p"))); done
  echo $((total + $(ps -o rss= -p "$1" 2>/dev/null || echo 0)))
}
(
  start=$SECONDS
  while running $pid; do
    rss=$(tree_rss $pid)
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
    sleep 0.2
  done
) < /dev/null > /dev/null &
if [ -n "$CAP_ARGV0" ]; then
  argv0=$CAP_ARGV0
  unset CAP_ARGV0
  exec -a "$argv0" "$@"
fi
exec "$@"
