#!/bin/sh
# A native dependency's provider: builds the helper archive when it is stale
# and prints it as the linker argument. Build output stays off stdout, which
# the compiler reads as linker arguments.
set -e
mkdir -p build
if [ ! -f build/libhelper.a ] || [ helper.c -nt build/libhelper.a ]; then
  cc -c helper.c -o build/helper.o >&2
  ar rcs build/libhelper.a build/helper.o >&2
fi
echo "$PWD/build/libhelper.a"
