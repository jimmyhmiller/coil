#!/bin/bash
# coil-balance against the reference's: every .coil file under DIRS
# (default: the reference's library), and copies of it damaged at evenly
# spaced brackets (one deleted) and lines (a stray closer put at their
# start), each answered as the reference answers it: the same output, the
# same messages, the same status, in plain and --strict modes.
# Usage: src/compiler/tests/balance.sh [DIR...]
here=$(cd "$(dirname "$0")/../../.." && pwd)
bal="${COIL_BALANCE:-$here/src/compiler/build/debug/coil-balance}"
cap="$here/src/compiler/tests/capped.sh"
ref="$here"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export COIL_BALANCE_LOG=0
same=0; differ=0
compare() {   # FILE [FLAGS...]
  local r o
  r=$(CAP_SECONDS=30 coil balance "$@" 2>&1; echo "status $?")
  o=$(CAP_SECONDS=30 "$cap" "$bal" "$@" 2>&1; echo "status $?")
  if [ "$r" = "$o" ]; then same=$((same+1)); else differ=$((differ+1)); echo "DIFF $* (from $source)"; fi
}
dirs=${*:-"$ref/src/stdlib"}
while read -r f; do
  source=$f
  compare "$f"
  # Damaged copies: the Kth of six evenly spaced brackets deleted, and a )
  # put at the start of the Kth of three evenly spaced lines.
  perl -e '
    local $/; open(my $h, "<", $ARGV[0]) or die; my $t = <$h>;
    my @at; while ($t =~ /[()\[\]]/g) { push @at, pos($t) - 1 }
    my @lines = (0); while ($t =~ /\n/g) { push @lines, pos($t) }
    for my $k (1..6) {
      last unless @at;
      my $i = $at[int($k * @at / 7)];
      open(my $o, ">", "$ARGV[1]/del$k.coil"); print $o substr($t, 0, $i) . substr($t, $i + 1);
    }
    for my $k (1..3) {
      my $i = $lines[int($k * @lines / 4)];
      open(my $o, ">", "$ARGV[1]/stray$k.coil"); print $o substr($t, 0, $i) . ")" . substr($t, $i);
    }' "$f" "$work"
  for v in "$work"/*.coil; do
    compare "$v"
    compare "$v" --strict
  done
  rm -f "$work"/*.coil
done < <(find $dirs -name '*.coil' | sort)
echo "$same same, $differ differ"
