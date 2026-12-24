#!/usr/bin/env bash
# run.sh REFERENCE CANDIDATE TREE WORK: whether two installed compilers (their prefixes) record the
# same facts, which coil.repl and coil.meta's queries read: of the compiler's source in TREE, a
# checkout (facts.coil), and in a session, before and after a redefinition (session.coil).
# WORK is a folder for a copy of TREE and the answers; nothing is removed from it.
# By hand; no step of CI. Compiling the source twice needs about 3 GB, one after the other.
set -u
here=$(cd "$(dirname "$0")" && pwd)
ref=$1 cand=$2 tree=$3 work=$4 failed=0
mkdir -p "$work/tree/session" || exit 2
rsync -a --exclude=.git --exclude=/build --exclude=/src/compiler/build "$tree/" "$work/tree/" || exit 2
cp "$here/facts.coil" "$work/tree/src/compiler/dsls/"
cp "$here/session.coil" "$here/facts.coil" "$work/tree/session/"

facts() { (cd "$work/tree/src/compiler" && "$1/bin/coil" check dsls/entry.coil --use facts > "$2" 2>&1); }
facts "$ref" "$work/source.ref" || { echo "the reference fails: $work/source.ref"; exit 2; }
facts "$cand" "$work/source.cand" || { echo "the candidate fails: $work/source.cand"; exit 1; }

cd "$work/tree/session" || exit 2
for x in sums hashmap references generics; do echo "$work/tree/src/examples/$x.coil"; done > files.txt
while read -r f; do cp "$f" one.coil; "$ref/bin/coil" check one.coil --use facts 2>&1; done < files.txt |
  sed -n 's/^deps \([^:]*\):.*/\1/p' | grep -v "[ ()]" | sort -u > names.txt
rm -f one.coil
for n in P K K::A f g; do echo "more.$n"; done >> names.txt
# The session finds the library of the coil first on PATH.
said() { PATH="$1/bin:$PATH"; "$1/bin/coil" build session.coil -o "session.$2" --quiet && "./session.$2" > "$work/session.$2" 2>&1; }
(said "$ref" ref) && (said "$cand" cand) || { echo "a session fails: $work/session.*"; exit 1; }
[ "$(grep -c '^submitted.* 0$\|^more 0$\|^again 0$' "$work/session.ref")" = 6 ] || { echo "a submission was refused: $work/session.ref"; exit 2; }

for what in source session; do
  if cmp "$work/$what.ref" "$work/$what.cand"; then echo "$what: the same, $(wc -l < "$work/$what.ref") lines"; else failed=1; fi
done
exit $failed
