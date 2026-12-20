#!/bin/zsh
# The Coil compiler built by the backend must work as the one built by LLVM
# does: built by each, it compiles itself to the same object.
#   scripts/native-backend/selfcheck.sh      (after python3 scripts/dev.py build candidate)
set -uo pipefail
tree=$(cd "$(dirname $0)/../.." && pwd)
cd "$tree"
# The compiler is the package src/compiler; what it writes is named from here.
cd src/compiler
$tree/build/bin/coil-candidate build --backend native -O2 --release -o $tree/build/bin/coil-self >/dev/null 2>&1 || { echo "selfcheck: the compiler did not build"; exit 1; }
$tree/build/bin/coil-candidate emit-obj . --backend native -O2 --no-debug -o $tree/build/self1.o >/dev/null 2>&1
$tree/build/bin/coil-self emit-obj . --backend native -O2 --no-debug -o $tree/build/self2.o >/dev/null 2>&1 || { echo "selfcheck: the compiler built by the backend failed to compile"; exit 1; }
cmp -s $tree/build/self1.o $tree/build/self2.o && echo "selfcheck: the compiler built by the backend rebuilds itself to the same object" || { echo "selfcheck: the objects differ"; exit 1; }
