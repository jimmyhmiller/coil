# Stage a private toolchain for one bootstrap invocation. The driver
# recognizes a lib/coil tree only when its executable is in <prefix>/bin.
# Each stage reads this checkout's library, even when its working directory
# has neither a manifest nor a compiler checkout. A second build has its
# own prefix and cannot replace these links or remove them on exit.
stage_lib_setup() {
  local prefix="$1"
  local lib="$prefix/lib/coil"
  mkdir -p "$prefix/bin" "$lib" || return 1
  ln -s "$PWD/src/stdlib" "$lib/stdlib" || return 1
  ln -s "$PWD/src/compiler" "$lib/compiler" || return 1
  ln -s "$PWD/src/compiler/prelude.coil" "$lib/prelude.coil" || return 1

  # Resolve native archives next to the stage binaries as in an install.
  scripts/native/build-curl.sh >&2 || return 1
  ln -s "$PWD/build/bin/native" "$prefix/bin/native"
}
