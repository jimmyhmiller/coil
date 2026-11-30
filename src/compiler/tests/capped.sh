#!/bin/bash
# Run a command with a ceiling on its memory and time, for sweeps over many
# programs: macOS does not enforce `ulimit -v`, so this watches the command's
# resident memory and stops it past CAP_MB (default 4096) or CAP_SECONDS
# (default 300). Exits as the command does; 137 when it was stopped, with the
# reason on stderr.
# CAP_ARGV0, when set, is the name the command is run under (its argv[0]),
# for a wrapper that stands in for the command.
# Usage: src/compiler/tests/capped.sh COMMAND ARGS...
cap_mb=${CAP_MB:-4096}
cap_seconds=${CAP_SECONDS:-300}
# A background job's stdin is /dev/null unless given: the command reads ours.
if [ -n "$CAP_ARGV0" ]; then
  argv0=$CAP_ARGV0
  unset CAP_ARGV0
  (exec -a "$argv0" "$@") <&0 &
else
  "$@" <&0 &
fi
pid=$!
start=$SECONDS
# The memory of the command and every process it started, in KB.
tree_rss() {
  local total=0 p
  for p in $(pgrep -P "$1") ; do total=$((total + $(tree_rss "$p"))); done
  echo $((total + $(ps -o rss= -p "$1" 2>/dev/null || echo 0)))
}
while kill -0 $pid 2>/dev/null; do
  rss=$(tree_rss $pid)
  if [ "$rss" -gt $((cap_mb * 1024)) ]; then
    pkill -9 -P $pid 2>/dev/null; kill -9 $pid 2>/dev/null; wait $pid 2>/dev/null
    echo "capped.sh: stopped at $((rss / 1024)) MB (limit $cap_mb MB): $*" >&2
    exit 137
  fi
  if [ $((SECONDS - start)) -gt "$cap_seconds" ]; then
    pkill -9 -P $pid 2>/dev/null; kill -9 $pid 2>/dev/null; wait $pid 2>/dev/null
    echo "capped.sh: stopped after $cap_seconds s: $*" >&2
    exit 137
  fi
  sleep 0.2
done
wait $pid
