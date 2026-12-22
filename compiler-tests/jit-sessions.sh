#!/bin/bash
# The reference's coil.jit fixtures (tests/jit), each built by this
# compiler into a host program of its own and run, as the reference's
# scripts/tests/jit-static-session.py runs them: the groups' working
# directories, namespace roots and arguments are that script's; then this
# repository's own (tests/jit: held_files, safety_prelude, checker_reports,
# refutable_default). A host's
# `coil` on PATH is this compiler, so a session reads the library beside it.
# A host compiles this whole compiler into itself, which takes over 4 GB
# (host_environment, which embeds its environment, about 4.4): hosts are
# built under a 6 GB ceiling.
# JIT_BUILD_FLAGS: flags each host and saved-state build adds, so the
# hosts may be optimized builds through LLVM (with
# COIL_PARALLEL_CODEGEN_MIN_FUNCTIONS=1, split into partitions).
# Usage: compiler-tests/jit-sessions.sh [-j N] [FIXTURE...]
here=$(cd "$(dirname "$0")/.." && pwd)
coil_root=$here
# The backend, a repository of its own (scripts/compiler/native_backend.py).
native_backend=$(python3 "$here/scripts/compiler/native_backend.py") || exit 1
fixtures="$coil_root/tests/jit"
rewrite="${REWRITE:-$here/src/compiler/build/debug/rewrite}"
cap="$here/compiler-tests/capped.sh"
jobs=3
if [ "$1" = "-j" ]; then jobs=$2; shift 2; fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/results"
ln -s "$rewrite" "$work/bin/coil"
export PATH="$work/bin:$PATH"
unset COIL_NAMESPACE_ROOTS

# The project the "project" group runs in, with a dependency by path.
project="$work/project"
mkdir -p "$project/src" "$project/dependency/src"
printf '[package]\nname = "project-host"\nsource-roots = ["src"]\n[dependencies]\nproject-dependency = { path = "dependency" }\n' > "$project/Coil.toml"
printf '[package]\nname = "project-dependency"\nsource-roots = ["src"]\n' > "$project/dependency/Coil.toml"
printf '(module project-dependency.values)\n(defn answer [] (-> i64) 42)\n' > "$project/dependency/src/values.coil"
printf '(module project-dependency.live-color)\n(import "coil.repl")\n(export value)\n(defn value [] (-> i64) 41)\n(defn __repl_vars [] (-> Code) (coil.repl/var-module))\n' > "$project/dependency/src/live_color.coil"
printf '(module project-dependency.shapes)\n(defstruct P-v1 [(x i64)])\n(defalias P P-v1)\n(defn get-v1 [(p P)] (-> i64) (.x p))\n(defalias get get-v1)\n' > "$project/dependency/src/shapes.coil"
printf '(module project-host.user)\n(import "project-dependency.shapes" :as shapes)\n(import "project-dependency.shapes" :use [P])\n(defn old [] (-> i64) (shapes/get (P :x 41)))\n' > "$project/src/user.coil"
# One whose Coil.toml is not a manifest.
broken="$work/broken-project"
mkdir -p "$broken"
printf '[package]\nname = "broken"\nentrypoint = "main.coil"\n' > "$broken/Coil.toml"
# The "providers" group's namespace root: a module, and source providers.
providers="$work/providers"
mkdir -p "$providers"
printf '(module retained.dependency)\n(defstruct Point [(x i64)])\n(defn point [] (-> Point) (Point :x 42))\n' > "$providers/dependency.coil"
printf '(module retained.provider)\n(import "coil.primitive" :as p)\n(defn read-source [(context Code)] (-> Code)\n  (p/code-read (p/code-str (p/code-nth context 2)) context))\n' > "$providers/provider.coil"
cat > "$providers/entry_provider2.coil" <<'EOF'
(module entry.provider2)
(import "coil.primitive" :as p)
(import "coil.slice" :use [subslice])

;; Each submission is one `(defn NAME …)`. It gets a fresh identity that is not
;; retained after publication, NAME is bound to it, and the submission supplies
;; its own entry.
(defn read-source [(context Code)] (-> Code)
  (let [path (p/code-str (p/code-nth context 1))
        digits (subslice path 5 (- (len path) 1))
        entry (p/syntax->datum (p/code-symbol `__coil_session_entry_s digits))
        read (p/code-read (p/code-str (p/code-nth context 2)) context)
        f (if (and (p/code-list? read) (= (get read 0) `do)) (get read 1) read)
        name (get f 1)
        version (p/syntax->datum (p/code-symbol name (p/code-str (p/code-symbol `_v digits))))
        (mut rest) (p/code-list-new)]
    (for [i (range 2 (len f))] (push! (mut rest) (get f i)))
    `(do (defn ~version ~@(p/code-list-done (load rest)))
         (defalias ~name ~version)
         (defn ~entry [] (-> i64) 0))))
EOF

# Where each fixture runs, as the reference's groups do.
group() {
  case "$1" in
    repl_import_var|project_context|project_free|defalias_imports) echo project ;;
    project_manifest_error) echo broken-project ;;
    static_no_replay|static_reader|designated_entry_revisions) echo providers ;;
    meta_main) echo meta-main ;;
    static_session|static_policy|static_dynamic|static_isolation|single_form_proof|retained_declarations|deferred_publication|repair_diagnostics|redefined_signature|qualified_names|session_imports|session_import_meta|import_tolerant_helper) echo sessions ;;
    *) echo other ;;
  esac
}

# MODE image: the session writes each state it accepts as an image and
# reads it back (session.loom: image_roundtrip), its results apart.
run_one() {
  local name=$1 mode=${2:-} tag="" g mod host out
  [ "$mode" = image ] && tag=.image
  out=$work/results/$1$tag
  g=$(group "$name")
  mod=$(sed -n 's/^(module \([^)]*\)).*/\1/p' "$fixtures/$name.coil" | head -1)
  host="$work/host_$name$tag.coil"
  # A fixture's main may take the host's arguments, and give any integer.
  if grep -q "^(defn main \[(argc" "$fixtures/$name.coil"; then
    printf '(module jit-host.%s)\n(import "%s" :as f0)\n(defn main [(argc i32) (argv (ptr (ptr i8)))] (-> i64) (cast i64 (f0/main argc argv)))\n' "$name" "$mod" > "$host"
  else
    printf '(module jit-host.%s)\n(import "%s" :as f0)\n(defn main [] (-> i64) (cast i64 (f0/main)))\n' "$name" "$mod" > "$host"
  fi
  if ! COIL_NAMESPACE_ROOTS="$fixtures" CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$host" -o "$work/host-$name$tag" --quiet $JIT_BUILD_FLAGS > "$out.log" 2>&1; then
    echo "FAIL $name$tag: the host does not build: $(grep -m1 error "$out.log")"; return
  fi
  local dir=$coil_root roots="" args=""
  case "$g" in
    project) dir=$project ;;
    broken-project) dir=$broken ;;
    providers) roots=$providers; args=$providers/dependency.coil ;;
    sessions) roots=$fixtures ;;
  esac
  ( cd "$dir" && if [ -n "$roots" ]; then export COIL_NAMESPACE_ROOTS=$roots; fi
    if [ "$g" = meta-main ]; then export COIL_META_MAIN=1; fi
    if [ "$mode" = image ]; then export REWRITE_IMAGE_ROUNDTRIP=1; fi
    CAP_SECONDS=600 "$cap" "$work/host-$name$tag" $args ) >> "$out.log" 2>&1
  local status=$?
  if [ $status -eq 0 ]; then echo "ok   $name$tag"; else echo "FAIL $name$tag: exit $status: $(grep -m1 -i 'error\|panic\|assert' "$out.log" | cut -c1-160)"; fi
}

# image_roundtrip: sessions whose states are each written as the image a
# built program's state holds and read back before the next submission:
# what a session goes on with from a loaded image is what it had.
image_roundtrip() {
  local n r failed=""
  for n in retained_code_state generic_replacement repl_policy retire_definitions const_across_submissions; do
    r=$(run_one "$n" image)
    case $r in ok*) ;; *) failed="$failed; $r" ;; esac
  done
  if [ -z "$failed" ]; then echo "ok   image_roundtrip"; else echo "FAIL image_roundtrip:${failed#;}"; fi
}
export -f image_roundtrip
export -f run_one group
export work fixtures rewrite cap coil_root native_backend project broken providers here

# source_graph reads a graph from the files it is given, as the reference's
# script runs it: a graph that loads, one whose dependency does not read,
# and an entry that is not there.
source_graph() {
  local out=$work/results/source_graph host=$work/host_source_graph.coil consumer=$work/consumer
  printf '(module jit-host.source-graph)\n(import "compiler.features.jit-source-graph" :as f0)\n(defn main [(argc i32) (argv (ptr (ptr i8)))] (-> i64) (cast i64 (f0/main argc argv)))\n' > "$host"
  if ! COIL_NAMESPACE_ROOTS="$fixtures" CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$host" -o "$work/host-source-graph" --quiet $JIT_BUILD_FLAGS > "$out.log" 2>&1; then
    echo "FAIL source_graph: the host does not build: $(grep -m1 error "$out.log")"; return
  fi
  mkdir -p "$consumer"
  printf '(module graph.entry)\n(import "coil.jit" :as jit)\n(import "graph.dependency" :as dep)\n(defn main [] (-> i64) (dep/value))\n' > "$consumer/entry.coil"
  printf '(module graph.dependency)\n(defn value [] (-> i64) 42)\n' > "$consumer/arbitrary-file-name.coil"
  local status=0
  (cd / && COIL_NAMESPACE_ROOTS=$consumer "$cap" "$work/host-source-graph" "$consumer/entry.coil") >> "$out.log" 2>&1 || status=1
  printf '(module graph.dependency)\n(defn value [\n' > "$consumer/arbitrary-file-name.coil"
  (cd / && COIL_NAMESPACE_ROOTS=$consumer "$cap" "$work/host-source-graph" "$consumer/entry.coil" invalid) >> "$out.log" 2>&1 || status=2
  (cd / && COIL_NAMESPACE_ROOTS=$consumer "$cap" "$work/host-source-graph" "$consumer/missing.coil" invalid) >> "$out.log" 2>&1 || status=3
  if [ $status -eq 0 ]; then echo "ok   source_graph"; else echo "FAIL source_graph: step $status"; fi
}
export -f source_graph

# A program that makes a session is built with the compiler's SDK; a
# compiler run from its build, which has no units of it, checks the SDK
# with the program, and the state it saves holds the whole compiler's
# checked program: such a build is given 6 GB.
# adopted_state is built with --emit-state and run with its state: as it is,
# with freed memory scribbled over; with the LLVM session; and with the state
# of another build of the same source, which it must refuse.
adopted_state() {
  local out=$work/results/adopted_state dir=$work/adopted status=0
  mkdir -p "$dir"
  if ! CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$fixtures/adopted_state.coil" -o "$dir/adopted" --emit-state "$dir/adopted.state" --quiet $JIT_BUILD_FLAGS > "$out.log" 2>&1; then
    echo "FAIL adopted_state: the program does not build: $(grep -m1 error "$out.log")"; return
  fi
  CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$fixtures/adopted_state.coil" -o "$dir/other" --emit-state "$dir/other.state" --quiet $JIT_BUILD_FLAGS >> "$out.log" 2>&1 || status=1
  MallocScribble=1 MallocPreScribble=1 CAP_SECONDS=600 "$cap" "$dir/adopted" "$dir/adopted.state" >> "$out.log" 2>&1 || status=$((status == 0 ? 2 : status))
  MallocScribble=1 MallocPreScribble=1 CAP_SECONDS=600 "$cap" "$dir/adopted" "$dir/adopted.state" llvm >> "$out.log" 2>&1 || status=$((status == 0 ? 3 : status))
  CAP_SECONDS=600 "$cap" "$dir/adopted" "$dir/other.state" foreign >> "$out.log" 2>&1 || status=$((status == 0 ? 4 : status))
  if [ $status -eq 0 ]; then echo "ok   adopted_state"; else echo "FAIL adopted_state: step $status"; fi
}
export -f adopted_state

# namespace_file is built in a project of its own with --emit-state, then run
# from another directory, with no project environment, on a module file
# written into that project after the build.
namespace_file() {
  local out=$work/results/namespace_file proj=$work/ns-project status=0
  mkdir -p "$proj"
  cp "$fixtures/namespace_file.coil" "$proj/app.coil"
  if ! COIL_NAMESPACE_ROOTS=$proj CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$proj/app.coil" -o "$work/ns-app" --emit-state "$work/ns-app.state" --quiet $JIT_BUILD_FLAGS > "$out.log" 2>&1; then
    echo "FAIL namespace_file: the program does not build: $(grep -m1 error "$out.log")"; return
  fi
  printf '(module ns.helper)\n(defn value [] (-> i64) 1)\n' > "$proj/helper.coil"
  local helper
  helper=$(cd "$proj" && pwd -P)/helper.coil
  (cd / && CAP_SECONDS=600 "$cap" "$work/ns-app" "$work/ns-app.state" "$helper") >> "$out.log" 2>&1 || status=$?
  if [ $status -eq 0 ]; then echo "ok   namespace_file"; else echo "FAIL namespace_file: exit $status"; fi
}
export -f namespace_file

# project_namespace_file: the same program built as a package is, from its
# Coil.toml: the module written into its source root after the build is
# found, and one written where the package excludes (ns.missing) is not.
project_namespace_file() {
  local out=$work/results/project_namespace_file proj=$work/nsp-project status=0
  mkdir -p "$proj/src/old"
  proj=$(cd "$proj" && pwd -P)
  printf '[package]\nname = "nsp"\nentry = "src/app.coil"\nexclude = ["src/old"]\n' > "$proj/Coil.toml"
  cp "$fixtures/namespace_file.coil" "$proj/src/app.coil"
  if ! (cd "$proj" && CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build -o "$work/nsp-app" --emit-state "$work/nsp-app.state" --quiet $JIT_BUILD_FLAGS) > "$out.log" 2>&1; then
    echo "FAIL project_namespace_file: the program does not build: $(grep -m1 error "$out.log")"; return
  fi
  printf '(module ns.helper)\n(defn value [] (-> i64) 1)\n' > "$proj/src/helper.coil"
  printf '(module ns.missing)\n(defn value [] (-> i64) 1)\n' > "$proj/src/old/missing.coil"
  (cd / && CAP_SECONDS=600 "$cap" "$work/nsp-app" "$work/nsp-app.state" "$proj/src/helper.coil") >> "$out.log" 2>&1 || status=$?
  if [ $status -eq 0 ]; then echo "ok   project_namespace_file"; else echo "FAIL project_namespace_file: exit $status"; fi
}
export -f project_namespace_file

# given_back_sources: a program whose module a transform before expansion
# gave back, built with --emit-state: the state's session lists that
# module's file (compiler-tests/jit/given_back_sources).
given_back_sources() {
  local out=$work/results/given_back_sources proj=$work/gb-project status=0
  rm -rf "$proj"; cp -R "$here/compiler-tests/jit/given_back_sources" "$proj"
  if ! COIL_NAMESPACE_ROOTS=$proj CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$proj/app.coil" -o "$work/gb-app" --emit-state "$work/gb-app.state" --quiet $JIT_BUILD_FLAGS > "$out.log" 2>&1; then
    echo "FAIL given_back_sources: the program does not build: $(grep -m1 error "$out.log")"; return
  fi
  (cd "$proj" && CAP_SECONDS=600 "$cap" "$work/gb-app" "$work/gb-app.state") >> "$out.log" 2>&1 || status=$?
  if [ $status -eq 0 ]; then echo "ok   given_back_sources"; else echo "FAIL given_back_sources: exit $status"; fi
}
export -f given_back_sources

# loom_maps: Loom's maps, with no compiler over them: the places a key put
# and removed over and over takes, and a layer over a map of text read whole,
# with what is freed written over (compiler-tests/loom-maps).
loom_maps() {
  local out=$work/results/loom_maps status=0
  if ! (cd "$here/compiler-tests/loom-maps" && CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build -o "$work/loom-maps" --quiet) > "$out.log" 2>&1; then
    echo "FAIL loom_maps: it does not build: $(grep -m1 error "$out.log")"; return
  fi
  MallocScribble=1 CAP_SECONDS=600 "$cap" "$work/loom-maps" >> "$out.log" 2>&1 || status=$?
  if [ $status -eq 0 ]; then echo "ok   loom_maps"; else echo "FAIL loom_maps: step $status"; fi
}
export -f loom_maps
# loom_counts: what Loom's counts give back, with no compiler over them: a
# chain nothing holds, a removed key's value, and a cycle, which stays and is
# told as held by no root (compiler-tests/ownership).
loom_counts() {
  local out=$work/results/loom_counts status=0 how
  if ! (cd "$here/compiler-tests/ownership" && CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build -o "$work/loom-counts" --quiet) > "$out.log" 2>&1; then
    echo "FAIL loom_counts: it does not build: $(grep -m1 error "$out.log")"; return
  fi
  LOOM_ARC_VERIFY=1 CAP_SECONDS=600 "$cap" "$work/loom-counts" >> "$out.log" 2>&1 || status=$?
  # a cell's one word read as what it is not ends the process, saying so
  for how in count moved; do
    if CAP_SECONDS=60 "$cap" "$work/loom-counts" $how > "$out.$how" 2>&1 || ! grep -q "loom: a .* was asked for .*, and its word is" "$out.$how"; then
      [ "$status" != 0 ] || status="$how, read as the other and not refused"
    fi
  done
  if [ "$status" = 0 ]; then echo "ok   loom_counts"; else echo "FAIL loom_counts: step $status"; fi
}
export -f loom_counts

# loom_faults: the table of loaded code the fault handler reads, with no
# compiler over it: more loaded and given back than it has entries, and its
# entries written while others read them (compiler-tests/loom-faults).
loom_faults() {
  local out=$work/results/loom_faults status=0
  if ! (cd "$here/compiler-tests/loom-faults" && CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build -o "$work/loom-faults" --quiet) > "$out.log" 2>&1; then
    echo "FAIL loom_faults: it does not build: $(grep -m1 error "$out.log")"; return
  fi
  CAP_SECONDS=600 "$cap" "$work/loom-faults" >> "$out.log" 2>&1 || status=$?
  if [ $status -eq 0 ]; then echo "ok   loom_faults"; else echo "FAIL loom_faults: step $status"; fi
}
export -f loom_faults

# host_called: a module a submission loads declares a function with its
# calling convention written, which nothing the program runs calls; the
# host finds it by its symbol and calls it (compiler-tests/jit/host_called).
host_called() {
  local out=$work/results/host_called proj=$work/hc-project status=0
  rm -rf "$proj"; cp -R "$here/compiler-tests/jit/host_called" "$proj"
  if ! COIL_NAMESPACE_ROOTS=$proj CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$proj/app.coil" -o "$work/hc-app" --quiet $JIT_BUILD_FLAGS > "$out.log" 2>&1; then
    echo "FAIL host_called: the host does not build: $(grep -m1 error "$out.log")"; return
  fi
  (cd / && COIL_NAMESPACE_ROOTS=$proj CAP_SECONDS=600 "$cap" "$work/hc-app") >> "$out.log" 2>&1 || status=$?
  if [ $status -eq 0 ]; then echo "ok   host_called"; else echo "FAIL host_called: exit $status"; fi
}
export -f host_called

# adopted_panic: a program built with --emit-state adopts its state; its
# session's code, bound to the program's panic runtime, panics while code
# run at compile time calls it (compiler-tests/jit/adopted_panic.coil).
adopted_panic() {
  local out=$work/results/adopted_panic status=0
  if ! CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$here/compiler-tests/jit/adopted_panic.coil" -o "$work/ap-app" --emit-state "$work/ap-app.state" --quiet $JIT_BUILD_FLAGS > "$out.log" 2>&1; then
    echo "FAIL adopted_panic: the program does not build: $(grep -m1 error "$out.log")"; return
  fi
  # From its source it has the compiler in its state, and takes 4.1 GB when nothing it
  # gives back is freed (LOOM_REGION_DEBUG).
  CAP_MB=6144 CAP_SECONDS=600 "$cap" "$work/ap-app" "$work/ap-app.state" >> "$out.log" 2>&1 || status=$?
  if [ $status -eq 0 ]; then echo "ok   adopted_panic"; else echo "FAIL adopted_panic: exit $status: $(grep -m1 step "$out.log")"; fi
}
export -f adopted_panic

# state_elf: the state of a program for x86-64 Linux, whose object is the
# native ELF backend's with debugging information: what a build that saves its
# state makes is counted, and the backend's state for the values a debugger
# follows had the storage of a list of the build's (native-x64.loom:
# x64_quick_compile), which was given back twice. Every state built for this
# machine goes through native.loom's. No machine need run it.
state_elf() {
  local out=$work/results/state_elf status=0
  MallocScribble=1 CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$here/compiler-tests/jit/adopted_panic.coil" -o "$work/elf-app" --emit-state "$work/elf-app.state" --target x86_64-unknown-linux-gnu --backend native --quiet $JIT_BUILD_FLAGS > "$out.log" 2>&1 || status=$?
  if [ $status -eq 0 ] && [ -s "$work/elf-app.state" ]; then echo "ok   state_elf"; else echo "FAIL state_elf: exit $status: $(grep -m1 error "$out.log")"; fi
}
export -f state_elf

# adopted_bytes: a program built with --emit-state gives its session a state
# cut short, junk, then its own, each written over once jit-session-adopt!
# returns, and the session is used (compiler-tests/jit/adopted_bytes.coil).
adopted_bytes() {
  local out=$work/results/adopted_bytes status=0
  if ! CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$here/compiler-tests/jit/adopted_bytes.coil" -o "$work/ab-app" --emit-state "$work/ab-app.state" --quiet $JIT_BUILD_FLAGS > "$out.log" 2>&1; then
    echo "FAIL adopted_bytes: the program does not build: $(grep -m1 error "$out.log")"; return
  fi
  if ! python3 "$here/compiler-tests/jit/other-layout.py" "$work/ab-app.state" "$work/ab-app.other" >> "$out.log" 2>&1; then echo "FAIL adopted_bytes: no state to alter"; return; fi
  # Its state is a gigabyte where the toolchain has no coil.jit unit for the
  # program, whose own compiler is then checked with it: the program holds it,
  # the altered one, and the copy it offers: 9 GB, with what is given back kept
  # (LOOM_REGION_DEBUG).
  MallocScribble=1 CAP_MB=13000 CAP_SECONDS=600 "$cap" "$work/ab-app" "$work/ab-app.state" "$work/ab-app.other" >> "$out.log" 2>&1 || status=$?
  if [ $status -eq 0 ]; then echo "ok   adopted_bytes"; else echo "FAIL adopted_bytes: exit $status: $(grep -m1 -A1 -e step -e '^capped.sh' "$out.log" | tr '\n' ' ' | cut -c1-200)"; fi
}
export -f adopted_bytes

# adopted_reading: a program built with --emit-state adopts its state, and
# a whole-program transform its session registers reads the program
# (compiler-tests/jit/adopted_reading.coil).
adopted_reading() {
  local out=$work/results/adopted_reading status=0
  if ! CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$here/compiler-tests/jit/adopted_reading.coil" -o "$work/ar-app" --emit-state "$work/ar-app.state" --quiet $JIT_BUILD_FLAGS > "$out.log" 2>&1; then
    echo "FAIL adopted_reading: the program does not build: $(grep -m1 error "$out.log")"; return
  fi
  CAP_SECONDS=600 "$cap" "$work/ar-app" "$work/ar-app.state" >> "$out.log" 2>&1 || status=$?
  if [ $status -eq 0 ]; then echo "ok   adopted_reading"; else echo "FAIL adopted_reading: exit $status: $(grep -m1 -A1 step "$out.log" | tail -1 | cut -c1-160)"; fi
}
export -f adopted_reading

# exact_tails: a program built optimized jumps to no function but where
# tail-calls says, once a checker asks (exact-tail-calls!), and its state says
# so; built without, its state says that too. At -O0 every jump is said.
exact_tails() {
  local out=$work/results/exact_tails dir=$work/exact-tails how level uses answer moved status=0
  mkdir -p "$dir"
  cp "$here/compiler-tests/jit/exact_tails.coil" "$dir/exact_tails.coil"
  cp "$here/compiler-tests/jit/exact_tails_lib.coil" "$dir/exact-tails-lib.coil"
  for how in "exact --release" "plain --release" "plain -O0"; do
    level=${how#* }; uses=""; answer=${how% *}
    if [ "$answer" = exact ]; then uses="--use exact-tails-lib"; fi
    if [ "$level" = -O0 ]; then answer=exact; moved=kept; else moved=moved; fi
    if ! (cd "$dir" && COIL_NAMESPACE_ROOTS=. CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build exact_tails.coil -o app --emit-state app.state --quiet $level $uses) > "$out.log" 2>&1; then
      echo "FAIL exact_tails: the program does not build ($how): $(grep -m1 error "$out.log")"; return
    fi
    CAP_SECONDS=600 "$cap" "$dir/app" "$dir/app.state" "$answer" "$moved" >> "$out.log" 2>&1 || status=$?
    if [ $status -ne 0 ]; then echo "FAIL exact_tails: $how: exit $status: $(grep -m1 -A1 step "$out.log" | tr '\n' ' ' | cut -c1-160)"; return; fi
  done
  echo "ok   exact_tails"
}
export -f exact_tails

# held_files: a program's state holds the files its build read. After the
# build, the module it imports is changed, then removed; a session adopting
# the state reads it as the build did (tests/jit/held_files.coil).
held_files() {
  local out=$work/results/held_files proj=$work/held-project status=0
  mkdir -p "$proj"
  cp "$here/compiler-tests/jit/held_files.coil" "$proj/app.coil"
  printf '(module held.helper)\n(const LIMIT 5)\n' > "$proj/helper.coil"
  if ! COIL_NAMESPACE_ROOTS=$proj CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$proj/app.coil" -o "$work/held-app" --emit-state "$work/held-app.state" --quiet $JIT_BUILD_FLAGS > "$out.log" 2>&1; then
    echo "FAIL held_files: the program does not build: $(grep -m1 error "$out.log")"; return
  fi
  printf '(module held.helper)\n(const LIMIT 9)\n' > "$proj/helper.coil"
  (cd / && CAP_SECONDS=600 "$cap" "$work/held-app" "$work/held-app.state") >> "$out.log" 2>&1 || status=$?
  if [ $status -eq 0 ]; then
    rm "$proj/helper.coil"
    (cd / && CAP_SECONDS=600 "$cap" "$work/held-app" "$work/held-app.state") >> "$out.log" 2>&1 || status=$((10 + $?))
  fi
  if [ $status -eq 0 ]; then echo "ok   held_files"; else echo "FAIL held_files: exit $status"; fi
}
export -f held_files

# This repository's fixtures (tests/jit) that are a host as they are: built
# and run; exit 0 passes. safety_prelude: a first submission that imports
# coil.safety, whose transform after expansion rewrites the library's
# modules the session loads, as Jim's widget host does. checker_reports:
# what a submission's checkers say is its diagnostic as the reference's.
# refutable_default: after that prelude, a match with a refutable arm on a
# library sum, whose lowered catch-all the checker reads (Jim's editor).
# comptime_resend: a submission whose comptime failed, sent again, runs it
# again. deferred_top: a submission's top-level macro calls are expanded
# once its transforms before expansion have run. dependents_cast: who casts to
# or from a type (its record's `cast`). tail_calls_told: what a definition calls in
# tail position (coil.meta: tail-calls). dependents_parity: what a
# definition depends on and what depends on a declaration, as the
# reference answers them (generics, defs, consts, parameters, written types).
# trait_given_back: a trait declared again in a submission whose module the
# transforms give back has its new methods alone (live-coil's
# trait-obj-list-signature). bound_declared_again: a generic bounded by a trait
# that is declared again, for a type that has the trait as it is now. literals_named: what a (fn ...) made,
# by a name of its own. warnings_kept: the warnings of a submission that compiled.
# compile_time_only: whether a function exists only while compiling. edits_kept: what a session keeps of a
# function defined again and of a struct laid out anew, over and over, in a
# program with live's transform, within live's soak budgets (on macOS,
# which it reads the process's footprint from). ended_inside: the same
# after a compile's thread, or an entry's, ended inside a call into coil.jit.
# cancelled_early, sent_again: what a compile that ended anywhere had under way,
# checked again when the same is sent again. declared_by_calls: what top-level
# macro calls declare, and transforms stage, is there for the rest.
# dropped_in_generics: a struct with a Drop is laid out anew, and what the library's
# generic impls were made into for it calls the drop that stands.
# declared_for_others: a trait, a struct and a sum declared again, whose module
# alone a transform gives back, are those another module's functions take.
# compiled_within: what compile-time code calls compiles in another session.
# numbered_alike: there, types and impls of the same names as the outer one's.
# compiles_refused: a call that compiles while another thread's does.
# texts_held: a text a host was given is there as long as what it was asked of says it.
# cancelled_in_turn: cancels of two sessions' submissions, in any order.
# compiled_at_once: two threads that take no care of each other, for 12 seconds.
own_one() {
  local name=$1 out=$work/results/$1
  if [[ $name = edits_kept || $name = ended_inside ]] && poisoned; then echo "skip $name: nothing given back is ever freed with LOOM_REGION_DEBUG"; return; fi
  if ! CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$here/compiler-tests/jit/$name.coil" -o "$work/own-$name" --quiet $JIT_BUILD_FLAGS > "$out.log" 2>&1; then
    echo "FAIL $name: the host does not build: $(grep -m1 error "$out.log")"; return
  fi
  (cd / && CAP_SECONDS=600 "$cap" "$work/own-$name") >> "$out.log" 2>&1
  local status=$?
  if [ $status -eq 0 ]; then echo "ok   $name"; else echo "FAIL $name: exit $status: $(head -1 "$out.log" | cut -c1-160)"; fi
}
export -f own_one

# sessions_at_once: two threads make a process's first sessions at once, and one
# makes sessions while the other frees its own. Which is lost, if one is, is chance: of
# 60 runs 18 lost one, with the list changed under no lock.
sessions_at_once() {
  local out=$work/results/sessions_at_once i
  if ! CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$here/compiler-tests/jit/sessions_at_once.coil" -o "$work/sessions-at-once" --quiet $JIT_BUILD_FLAGS > "$out.log" 2>&1; then
    echo "FAIL sessions_at_once: the host does not build: $(grep -m1 error "$out.log")"; return
  fi
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if ! CAP_SECONDS=120 "$cap" "$work/sessions-at-once" > "$out.$i" 2>&1; then echo "FAIL sessions_at_once: run $i: $(head -1 "$out.$i" | cut -c1-160)"; return; fi
  done
  echo "ok   sessions_at_once"
}
export -f sessions_at_once

# The demo in the reference's src/examples/jit_expose: its output is its
# contract.
jit_expose() {
  local out=$work/results/jit_expose status=0
  if ! COIL_NAMESPACE_ROOTS=$coil_root/src/examples CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$coil_root/src/examples/jit_expose/demo.coil" -o "$work/jit-expose-demo" --quiet $JIT_BUILD_FLAGS > "$out.log" 2>&1; then
    echo "FAIL jit_expose: the demo does not build: $(grep -m1 error "$out.log")"; return
  fi
  (cd "$coil_root" && CAP_SECONDS=600 "$cap" "$work/jit-expose-demo") > "$out.out" 2>> "$out.log" || status=1
  for line in "status 0" "calls = 1" "expects a reference to example.jit-expose.app.Point, got i64" "call to undefined function 'no-such-function'" "the program reads 41"; do
    grep -qF "$line" "$out.out" || { status=2; echo "missing: $line" >> "$out.log"; }
  done
  if [ $status -eq 0 ]; then echo "ok   jit_expose"; else echo "FAIL jit_expose: step $status"; fi
}
export -f jit_expose

# A program that imports coil.jit, built by this compiler installed as a
# toolchain is (<prefix>/bin/coil beside <prefix>/lib/coil: stdlib, the SDK
# and the prelude), and invoked as bin/coil from the prefix: its first build
# makes the shipped coil.jit unit and links it, and the unit's interface
# must read back. The interface of a Loom module's several impls at one place
# was written twice, and its full names refused as dotted; the unit's build
# ran bin/coil from the SDK's directory. A session in such a program checks
# a submission that imports coil.jit against the unit (step 7: it checked the
# SDK's sources, keying the unit by the program's bytes).
shipped_unit() {
  local out=$work/results/shipped_unit prefix=$work/shipped status=0
  mkdir -p "$prefix/bin" "$prefix/lib/coil"
  cp "$rewrite" "$prefix/bin/coil"
  ln -s "$coil_root/src/stdlib" "$prefix/lib/coil/stdlib"
  ln -s "$coil_root/src/compiler" "$prefix/lib/coil/compiler"
  ln -s "$native_backend" "$prefix/lib/coil/native-backend"
  cp "$coil_root/src/compiler/prelude.coil" "$prefix/lib/coil/prelude.coil"
  cp "$fixtures/repl_const_eval.coil" "$prefix/host.coil"
  # The library the prefix's own: a COIL_STDLIB the suite runs with would
  # make it another's, whose SDK is not this compiler's.
  (cd "$prefix" && env -u COIL_STDLIB CAP_MB=6144 CAP_SECONDS=900 "$cap" bin/coil build host.coil -o host $JIT_BUILD_FLAGS) > "$out.log" 2>&1 || status=1
  grep -q "could not build the coil.jit unit" "$out.log" && status=2
  ls "$prefix"/lib/coil/units/*/*/*/interface.coil > /dev/null 2>&1 || status=3
  [ $status = 0 ] && { (cd / && CAP_SECONDS=600 "$cap" "$prefix/host") >> "$out.log" 2>&1 || status=4; }
  # A session in the program, its toolchain the prefix's coil, checks a
  # submission that imports coil.jit against the prefix's unit: none of the
  # SDK's functions is checked (REWRITE_TRACE says each it checks), as one
  # its unit's interface declares is not.
  # Built in a directory of its own: one in the prefix would read the
  # prefix's library as modules of its own.
  mkdir -p "$work/sdk_host"
  cp "$here/compiler-tests/jit/session_sdk_unit.coil" "$work/sdk_host/host.coil"
  [ $status = 0 ] && { (cd "$work/sdk_host" && env -u COIL_STDLIB CAP_MB=6144 CAP_SECONDS=900 "$cap" "$prefix/bin/coil" build host.coil -o host $JIT_BUILD_FLAGS) >> "$out.log" 2>&1 || status=5; }
  [ $status = 0 ] && { (cd / && env -u COIL_STDLIB PATH="$prefix/bin:$PATH" REWRITE_TRACE=1 CAP_SECONDS=600 "$cap" "$work/sdk_host/host") > "$out.trace" 2>&1 || status=6; }
  [ $status = 0 ] && grep -q "^checking coil\.compiler\.jit_api/" "$out.trace" && status=7
  if [ $status -eq 0 ]; then echo "ok   shipped_unit"; else echo "FAIL shipped_unit: step $status: $(grep -m1 -e error -e 'could not' "$out.log")"; fi
}
export -f shipped_unit

# other_compiler: a toolchain whose SDK was changed after its coil was built
# (two fields of one record of the compiler's change places): a program it
# builds with --emit-state refuses its state (compiler-tests/jit/other_compiler.coil).
other_compiler() {
  local out=$work/results/other_compiler prefix=$work/other status=0 model
  mkdir -p "$prefix/bin" "$prefix/lib/coil/compiler" "$work/other_host"
  cp "$rewrite" "$prefix/bin/coil"
  ln -s "$coil_root/src/stdlib" "$prefix/lib/coil/stdlib"
  ln -s "$native_backend" "$prefix/lib/coil/native-backend"
  cp "$coil_root/src/compiler/prelude.coil" "$prefix/lib/coil/prelude.coil"
  (cd "$coil_root/src/compiler" && find . \( -path ./build -o -path ./.coil \) -prune -o -type f -print | tar cf - -T -) | tar xf - -C "$prefix/lib/coil/compiler"
  python3 "$coil_root/scripts/compiler/native_backend.py" name-beside "$prefix/lib/coil/compiler/Coil.toml"
  model=$prefix/lib/coil/compiler/src/model.loom
  sed -e 's/^  hoist_keys: fresh List\[Text\],$/  SWAPPED/' -e 's/^  hoist_names: fresh List\[Text\],$/  hoist_keys: fresh List[Text],/' -e 's/^  SWAPPED$/  hoist_names: fresh List[Text],/' \
    "$coil_root/src/compiler/src/model.loom" > "$model"
  cmp -s "$model" "$coil_root/src/compiler/src/model.loom" && { echo "FAIL other_compiler: model.loom has no fields to swap"; return; }
  cp "$here/compiler-tests/jit/other_compiler.coil" "$work/other_host/app.coil"
  if ! (cd "$work/other_host" && env -u COIL_STDLIB CAP_MB=6144 CAP_SECONDS=900 "$cap" "$prefix/bin/coil" build app.coil -o app --emit-state app.state --quiet $JIT_BUILD_FLAGS) > "$out.log" 2>&1; then
    echo "FAIL other_compiler: the program does not build: $(grep -m1 error "$out.log")"; return
  fi
  (cd "$work/other_host" && env -u COIL_STDLIB PATH="$prefix/bin:$PATH" CAP_SECONDS=600 "$cap" ./app app.state) >> "$out.log" 2>&1 || status=$?
  if [ $status -eq 0 ]; then echo "ok   other_compiler"; else echo "FAIL other_compiler: exit $status: $(grep -m1 step "$out.log" | cut -c1-200)"; fi
}
export -f other_compiler

# adopted_rings: a program that adopted its state, edited, with the verifier
# looking now and then for what nothing holds but itself, and as many dropped
# declarations held after 24 relayouts as after 6, of a struct of the session's
# and of one the program was built with
# (compiler-tests/jit/adopted_rings.coil).
adopted_rings() {
  local out=$work/results/adopted_rings looks held
  if ! CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$here/compiler-tests/jit/adopted_rings.coil" -o "$work/rings-app" --emit-state "$work/rings-app.state" --quiet $JIT_BUILD_FLAGS > "$out.log" 2>&1; then
    echo "FAIL adopted_rings: the program does not build: $(grep -m1 error "$out.log")"; return
  fi
  # With the compiler in it from its source, and not as the unit coil.jit, the
  # program's state has the compiler's own modules: 1 GB, for 20 MB, which the
  # verifier goes through at each look.
  if [ "$(wc -c < "$work/rings-app.state")" -gt 300000000 ]; then echo "skip adopted_rings: the program has the compiler in it from its source"; return; fi
  if ! LOOM_ARC_TRIALS=1 LOOM_ARC_VERIFY=9 CAP_MB=8192 CAP_SECONDS=900 "$cap" "$work/rings-app" "$work/rings-app.state" > "$out.log" 2> "$out.err"; then
    echo "FAIL adopted_rings: $(cat "$out.log" "$out.err" | grep -m2 -e capped.sh -e step -e panic | tr '\n' ' ' | cut -c1-200)"; return
  fi
  looks=$(grep -c 'gone through from the roots' "$out.err")
  if [ "$looks" -lt 2 ]; then echo "FAIL adopted_rings: the verifier looked $looks times, which shows nothing"; return; fi
  if grep 'gone through from the roots' "$out.err" | grep -qv '; 0 cells and 0 blocks kept'; then
    echo "FAIL adopted_rings: $(grep 'gone through from the roots' "$out.err" | tail -1 | cut -c1-200); $(grep 'kept for nothing: ' "$out.err" | tail -2 | tr '\n' ' ')"; return
  fi
  held=$(awk '
    /^loom: dropped/ { dropped = $3 }
    /^mark/ { held[$2, $3] = dropped; marks++ }
    END {
      if (marks != 48 || held["image", 24] == "") { print "only " marks + 0 " edits were marked"; exit }
      for (i = split("session image", of, " "); i > 0; i--)
        if (held[of[i], 24] > held[of[i], 6]) printf "a struct of the %s: %d dropped declarations held after 6 edits and %d after 24; ", of[i], held[of[i], 6], held[of[i], 24]
    }' "$out.err")
  if [ -n "$held" ]; then echo "FAIL adopted_rings: $held"; return; fi
  echo "ok   adopted_rings ($looks looks)"
}
export -f adopted_rings

# operands_edited: functions with macro calls for operands defined again 60 times,
# with the verifier looking at each third time for what nothing holds but itself,
# and no dropped declaration held at the end (compiler-tests/jit/operands_edited.coil).
operands_edited() {
  local out=$work/results/operands_edited looks held
  if ! CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$here/compiler-tests/jit/operands_edited.coil" -o "$work/operands-edited" --quiet $JIT_BUILD_FLAGS > "$out.log" 2>&1; then
    echo "FAIL operands_edited: the host does not build: $(grep -m1 error "$out.log")"; return
  fi
  if ! (cd / && LOOM_ARC_TRIALS=1 LOOM_ARC_VERIFY=3 CAP_MB=8192 CAP_SECONDS=900 "$cap" "$work/operands-edited") > "$out.log" 2> "$out.err"; then
    echo "FAIL operands_edited: $(head -2 "$out.log" | tr '\n' ' ' | cut -c1-200)"; return
  fi
  looks=$(grep -c 'gone through from the roots' "$out.err")
  if [ "$looks" -lt 15 ]; then echo "FAIL operands_edited: the verifier looked $looks times, which shows nothing"; return; fi
  if grep 'gone through from the roots' "$out.err" | grep -qv '; 0 cells and 0 blocks kept'; then
    echo "FAIL operands_edited: $(grep 'gone through from the roots' "$out.err" | grep -v '; 0 cells and 0 blocks kept' | tail -1 | cut -c1-200)"; return
  fi
  held=$(awk '/^loom: dropped/ { n = $3; any = 1 } END { print any ? n : "unsaid" }' "$out.err")
  if [ "$held" != 0 ]; then echo "FAIL operands_edited: dropped declarations held at the end: $held"; return; fi
  echo "ok   operands_edited ($looks looks)"
}
export -f operands_edited

# comptime_let_go: what is come to from the roots after 48 edits of something with code
# that runs at compile time is as much as after 24, but for the few cells and blocks
# that any edit leaves (compiler-tests/jit/comptime_let_go.coil).
comptime_let_go() {
  local out=$work/results/comptime_let_go said
  if ! CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$here/compiler-tests/jit/comptime_let_go.coil" -o "$work/comptime-let-go" --quiet $JIT_BUILD_FLAGS > "$out.log" 2>&1; then
    echo "FAIL comptime_let_go: the host does not build: $(grep -m1 error "$out.log")"; return
  fi
  if ! (cd / && LOOM_ARC_VERIFY=6 CAP_MB=8192 CAP_SECONDS=900 "$cap" "$work/comptime-let-go") > "$out.log" 2> "$out.err"; then
    echo "FAIL comptime_let_go: $(head -2 "$out.log" | tr '\n' ' ' | cut -c1-200)"; return
  fi
  said=$(awk '
    /gone through from the roots/ {
      for (j = 1; j < NF; j++) if ($j == "roots:") { c = $(j + 1); b = $(j + 4) }
      if ($0 !~ /; 0 cells and 0 blocks kept/) bad = $0
    }
    /^mark/ { cells[$2, $3] = c; blocks[$2, $3] = b; marks++ }
    END {
      if (marks != 240 || cells[0, 24] + 0 == 0) { print "FAIL: " marks + 0 " edits marked, " cells[0, 24] + 0 " cells come to"; exit }
      if (bad != "") { print "FAIL: " bad; exit }
      split("a comptime in a function|a macro|a macro given its arguments in memory|a constant|a function with none", name, "|")
      for (k = 4; k >= 0; k--) {
        x = (cells[k, 48] - cells[k, 24]) / 24; y = (blocks[k, 48] - blocks[k, 24]) / 24
        if (k == 4) { c0 = x; b0 = y; continue }
        if (x > c0 + 4 || y > b0 + 4) wrong = wrong sprintf(" %s: %.1f cells and %.1f blocks an edit, and %.1f and %.1f for a function with no compile-time code;", name[k + 1], x, y, c0, b0)
      }
      print (wrong != "" ? "FAIL:" wrong : "ok")
    }' "$out.err")
  if [ "$said" = ok ]; then echo "ok   comptime_let_go"; else echo "FAIL comptime_let_go:${said#FAIL:}"; fi
}
export -f comptime_let_go

# nothing_kept: a REPL session's modules hold as many forms after 30 submissions as
# after 10, each of which retires the function the one before defined, defines its own,
# and writes a form that expands to nothing, as live's `(lowered)` is `(do)`. Each such
# form stayed, for good, and every later submission went through all of them
# (session.loom: forms_as_they_are; coil-bugs c6816x89k3u: in live's sessions, an eval
# after 6,000 took 12 ms more than the first).
nothing_kept() {
  local out=$work/results/nothing_kept i counts
  { echo ':compile (defn nothing [] (-> Code) `(do))'
    for i in $(seq 0 29); do
      if [ "$i" -gt 0 ]; then echo ":compile (retire-defn e$((i - 1))) (defn* e$i [] (-> i64) $i) (nothing)"; else echo ":compile (defn* e0 [] (-> i64) 0) (nothing)"; fi
      [ "$i" = 9 ] || [ "$i" = 29 ] && echo ":memory"
    done; } > "$out.in"
  if ! (cd / && CAP_MB=4096 CAP_SECONDS=600 "$cap" "$rewrite" repl < "$out.in") > "$out.log" 2>&1; then
    echo "FAIL nothing_kept: the REPL failed: $(grep -m1 -i error "$out.log" | cut -c1-160)"; return
  fi
  counts=$(sed -n 's/.* \([0-9][0-9]*\) forms in them.*/\1/p' "$out.log" | tr '\n' ' ')
  set -- $counts
  if [ $# -ne 2 ]; then echo "FAIL nothing_kept: :memory said ${#} form counts: $(grep -m1 -i error "$out.log" | cut -c1-160)"; return; fi
  if [ "$2" -gt "$1" ]; then echo "FAIL nothing_kept: $1 forms after 10 submissions and $2 after 30"; else echo "ok   nothing_kept"; fi
}
export -f nothing_kept

# edits_flat: what the runtime says of each edit's trials (compiler-tests/jit/edits_flat.coil):
# as many dropped declarations held after the 50th of one edit as after the
# 10th, and at most twice as much gone through for it in a program ten times the
# size.
edits_flat() {
  local out=$work/results/edits_flat said
  if ! CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$here/compiler-tests/jit/edits_flat.coil" -o "$work/edits-flat" --quiet $JIT_BUILD_FLAGS > "$out.log" 2>&1; then
    echo "FAIL edits_flat: the host does not build: $(grep -m1 error "$out.log")"; return
  fi
  if ! (cd / && LOOM_ARC_TRIALS=1 CAP_SECONDS=900 "$cap" "$work/edits-flat") > "$out.log" 2> "$out.err"; then
    echo "FAIL edits_flat: $(head -2 "$out.log" | tr '\n' ' ' | cut -c1-200)"; return
  fi
  said=$(awk '
    /^loom: dropped/ { dropped = $3; through = $7 }
    /^mark/ { held[$2, $3, $4] = dropped; gone[$2, $3, $4] = through; marks++ }
    END {
      split("a function|a struct laid out anew", name, "|")
      if (marks != 200 || through == 0) { print "FAIL: " marks " edits marked, " through + 0 " gone through"; exit }
      for (k = 0; k < 2; k++) {
        for (n = 20; n <= 200; n += 180) {
          if (held[n, k, 50] > held[n, k, 10]) bad = bad sprintf(" %s, of %d: %d dropped declarations held after 10 and %d after 50;", name[k + 1], n, held[n, k, 10], held[n, k, 50])
          each[n] = (gone[n, k, 50] - gone[n, k, 10]) / 40
        }
        if (each[200] > 2 * each[20]) bad = bad sprintf(" %s: %d gone through an edit in the small program and %d in the large;", name[k + 1], each[20], each[200])
        said = said sprintf("%s%s: %d and %d gone through, %d held", k ? "; " : "", name[k + 1], each[20], each[200], held[200, k, 50])
      }
      print (bad != "" ? "FAIL:" bad : "ok (" said ")")
    }' "$out.err")
  case $said in ok*) echo "ok   edits_flat ${said#ok }" ;; *) echo "FAIL edits_flat:${said#FAIL:}" ;; esac
}
export -f edits_flat

# edits_go_through: what the compiler says it went through for each edit
# (compiler-tests/jit/edits_go_through.coil), after the first two of its kind: as much in a
# program of 400 functions as in one of 20, and the impls as often for an edit of forty
# functions as for one of one.
edits_go_through() {
  local out=$work/results/edits_go_through said
  if ! CAP_MB=6144 CAP_SECONDS=900 "$cap" "$rewrite" build "$here/compiler-tests/jit/edits_go_through.coil" -o "$work/edits-go-through" --quiet $JIT_BUILD_FLAGS > "$out.log" 2>&1; then
    echo "FAIL edits_go_through: the host does not build: $(grep -m1 error "$out.log")"; return
  fi
  if ! (cd / && COIL_TRACE=1 CAP_SECONDS=900 "$cap" "$work/edits-go-through") > "$out.log" 2> "$out.err"; then
    echo "FAIL edits_go_through: $(head -2 "$out.log" | tr '\n' ' ' | cut -c1-200)"; return
  fi
  said=$(awk '
    $1 == "coil-trace" && ($3 == "submission.forms" || $3 == "impls.gone") { sum[$3] += $4 }
    $1 == "mark" { marks++; for (w in sum) at[w, $2, $3, $4] = sum[w] }
    END {
      split("submission.forms impls.gone", what, " ")
      if (marks != 32) { print "FAIL: " marks + 0 " edits marked"; exit }
      for (k = 1; k <= 2; k++) {
        w = what[k]
        for (e = 0; e < 2; e++) {
          small[w, e] = at[w, 20, e, 8] - at[w, 20, e, 2]; large = at[w, 400, e, 8] - at[w, 400, e, 2]
          # A count that says nothing guards nothing.
          if (small[w, e] <= 0) bad = bad " " w " counts nothing;"
          if (large != small[w, e]) bad = bad sprintf(" %s: %d for six edits of %d in 20 functions and %d in 400;", w, small[w, e], e ? 41 : 1, large)
          said = said sprintf("%s%s of %d: %d", said != "" ? ", " : "", w, e ? 41 : 1, small[w, e])
        }
      }
      if (small["impls.gone", 1] != small["impls.gone", 0]) bad = bad sprintf(" impls.gone: %d for six edits of one function and %d for six of 41;", small["impls.gone", 0], small["impls.gone", 1])
      print (bad != "" ? "FAIL:" bad : "ok (" said ")")
    }' "$out.err")
  case $said in ok*) echo "ok   edits_go_through ${said#ok }" ;; *) echo "FAIL edits_go_through:${said#FAIL:}" ;; esac
}
export -f edits_go_through

# Whether what is given back is written over and kept (LOOM_REGION_DEBUG), so
# that nothing is freed: what a session grows by says nothing then.
poisoned() { [ -n "${LOOM_REGION_DEBUG:-}" ]; }
export -f poisoned

# memory_kept: what each edit of live's own program leaves behind, against
# live's budgets (scripts/dev.py memory --check; docs/rewrite/memory-tool.md):
# one that fails names the field of the compiler that holds the most. live's
# budget for a struct laid out anew, 200 KB, is of what an edit leaves after a
# warm-up of 30 (tests/running/soak.py: WARM), so it is measured so, over the 60
# after. Five runs of a relayout so said 181 to 191 KB an edit (live 9952afb),
# where shorter runs of one build said 207 to 232 and 357 to 388: the first
# edits double the tables, and leave more besides. They are memory too, so what
# they left is said, and not judged. field is the same edit as a person makes it
# in a program of another shape, 162 to 174; sum and trait are the two ordinary
# edits found to leave the most, some 1180 each, where soak's one struct was
# within the budget (docs/rewrite/memory-tool.md).
# It is live's program, and needs a checkout of live: without one it is
# neither passed nor failed.
memory_kept() {
  local out=$work/results/memory_kept live=${LIVE_CHECKOUT:-$HOME/Documents/Code/projects/live-coil-2} status=0
  if poisoned; then echo "skip memory_kept: nothing given back is ever freed with LOOM_REGION_DEBUG"; return; fi
  if [ ! -f "$live/tests/running/soak.py" ]; then echo "skip memory_kept: no checkout of live at $live (LIVE_CHECKOUT says where)"; return; fi
  # what stops a program that runs away, before one is run
  python3 "$here/scripts/memory/guard_test.py" > "$out.log" 2>&1 || { echo "FAIL memory_kept: the stop on memory: $(grep -m1 '^FAIL' "$out.log")"; return; }
  local check=("$cap" python3 "$here/scripts/dev.py" memory --check --compiler "$rewrite" --live "$live")
  CAP_MB=6144 CAP_SECONDS=900 "${check[@]}" --warm 8 --edits 18 eval function >> "$out.log" 2>&1 || status=1
  CAP_MB=6144 CAP_SECONDS=2400 "${check[@]}" --warm 30 --edits 60 relayout field sum trait >> "$out.log" 2>&1 || status=1
  if [ $status -eq 0 ]; then echo "ok   memory_kept$(sed -n 's/^ *\(relayout: edits .*\)/ (\1)/p' "$out.log")"; else echo "FAIL memory_kept: $(grep -e '^FAIL' -e '^memory:' "$out.log" | tr '\n' ' ')"; fi
}
export -f memory_kept

# without_unit: a program with the compiler in it from its source and not as the
# prebuilt unit, which a library beside no toolchain's own makes of it: what a build
# left unoptimized reads, and an optimized unit does not. Submissions are taken, refused
# and given up (compiler-tests/jit/rejected_instances.coil), and what is given back is
# written over and kept. Two lists of code it had published were read as they were freed,
# after the region they were in: 64 of these tests crashed so, and none with the unit.
without_unit() {
  local out=$work/results/without_unit lib=$work/apart/lib/coil status=0
  mkdir -p "$lib"
  cp -R "$coil_root/src/stdlib" "$lib/stdlib"
  ln -s "$native_backend" "$lib/native-backend"
  cp "$coil_root/src/compiler/prelude.coil" "$lib/prelude.coil"
  ln -s "$coil_root/src/compiler" "$lib/compiler"
  if ! COIL_STDLIB=$lib/stdlib CAP_MB=6144 CAP_SECONDS=1200 "$cap" "$rewrite" build "$here/compiler-tests/jit/rejected_instances.coil" -o "$work/without-unit" $JIT_BUILD_FLAGS > "$out.log" 2>&1; then
    echo "FAIL without_unit: the host does not build: $(grep -m1 error "$out.log")"; return
  fi
  if grep -q "building coil.jit for" "$out.log"; then echo "FAIL without_unit: it was built with the unit, which is what it is to be without"; return; fi
  COIL_STDLIB=$lib/stdlib MallocScribble=1 LOOM_REGION_DEBUG=1 CAP_MB=8192 CAP_SECONDS=600 "$cap" "$work/without-unit" >> "$out.log" 2>&1 || status=$?
  if [ $status -eq 0 ]; then echo "ok   without_unit"; else echo "FAIL without_unit: exit $status: $(grep -m1 -e '^panic' -e '^FAIL' "$out.log" | cut -c1-200)"; fi
}
export -f without_unit

# adopted_anywhere: a program built with --emit-state by a toolchain of its own
# adopts its state with no coil on PATH, with another first on it, and with that
# toolchain's compiler replaced as it runs and before, then gone (compiler-tests/jit/adopted_anywhere.coil).
adopted_anywhere() {
  local out=$work/results/adopted_anywhere prefix=$work/anywhere host=$work/anywhere_host bare=/usr/bin:/bin:/usr/sbin:/sbin how
  mkdir -p "$prefix/bin" "$prefix/lib/coil/compiler" "$host/other"
  cp "$rewrite" "$prefix/bin/coil"
  ln -s "$coil_root/src/stdlib" "$prefix/lib/coil/stdlib"
  ln -s "$native_backend" "$prefix/lib/coil/native-backend"
  cp "$coil_root/src/compiler/prelude.coil" "$prefix/lib/coil/prelude.coil"
  (cd "$coil_root/src/compiler" && find . \( -path ./build -o -path ./.coil \) -prune -o -type f -print | tar cf - -T -) | tar xf - -C "$prefix/lib/coil/compiler"
  python3 "$coil_root/scripts/compiler/native_backend.py" name-beside "$prefix/lib/coil/compiler/Coil.toml"
  cp "$here/compiler-tests/jit/adopted_anywhere.coil" "$host/app.coil"
  printf '#!/bin/sh\nexit 1\n' > "$host/other/coil"; chmod +x "$host/other/coil"
  if ! (cd "$host" && env -u COIL_STDLIB CAP_MB=6144 CAP_SECONDS=900 "$cap" "$prefix/bin/coil" build app.coil -o app --emit-state app.state --quiet $JIT_BUILD_FLAGS) > "$out.log" 2>&1; then
    echo "FAIL adopted_anywhere: the program does not build: $(grep -m1 error "$out.log")"; return
  fi
  for how in "its own:$prefix/bin:there" "none::there" "another:$host/other:there" "replaced under it:$prefix/bin:moved" "replaced:$prefix/bin:moved" "gone::moved"; do
    local name=${how%%:*} rest=${how#*:} under=
    [ "$name" = "replaced under it" ] && under=$prefix/bin/coil
    [ "$name" = replaced ] && { rm "$prefix/bin/coil"; cp "$host/other/coil" "$prefix/bin/coil"; }
    [ "$name" = gone ] && rm "$prefix/bin/coil"
    if ! (cd "$host" && env -u COIL_STDLIB PATH="${rest%:*}:$bare" CAP_SECONDS=600 "$cap" ./app app.state "${rest##*:}" $under) >> "$out.log" 2>&1; then
      echo "FAIL adopted_anywhere: with the coil found $name: $(grep -A1 step "$out.log" | tail -2 | tr '\n' ' ' | cut -c1-260)"; return
    fi
  done
  echo "ok   adopted_anywhere"
}
export -f adopted_anywhere

# scratch_footprint reads macOS's process footprint (proc_pid_rusage) to
# see malloc's large-block cache given back: it runs on macOS only, as the
# reference's harness runs it. So does edits_kept, which reads the same, and
# memory_kept, whose blocks macOS alone says.
macos_only=
macos_own="edits_kept memory_kept ended_inside"
[ "$(uname)" = Darwin ] || { macos_only='^scratch_footprint$'; macos_own=; }
names=${*:-$(ls "$fixtures"/*.coil | xargs -n1 basename | sed 's/\.coil$//' | grep -v -e '_lib$' -e '^host_environment_' ${macos_only:+-e "$macos_only"}) handed_in_order written_twice jit_expose held_files shipped_unit safety_prelude checker_reports refutable_default comptime_resend deferred_top image_roundtrip comptime_redefined comptime_overflow given_back_sources dependents_parity dependents_cast tail_calls_told pointer_calls_told exact_tails trait_given_back bound_declared_again literals_named warnings_kept compile_time_only accepted_kept adopted_panic adopted_bytes env_texts_allocated adopted_reading check_error_again abort_then_overflow impl_given_back trait_declared_again type_ref_written struct_declared_again sum_declared_again host_called reclaimed_names given_back_dotted impl_methods_modeled monomorphs_reported loom_maps hoisted_again hoisted_let_go comptime_cell project_namespace_file variant_moved outlives_code code_given_back loom_faults compiles_ended exit_list_kept reclaim_chain host_text_freed other_compiler cancelled_place relayout_given_back modules_in_text static_storage instances_listed type_ids settled_layers rejected_instances adopted_anywhere forms_doubled state_elf edited_while_running without_unit edits_flat edits_go_through adopted_rings loom_counts operands_edited monomorphs_listed exits_registered exits_at_end cancelled_deep comptime_let_go comptime_left large_frames pointer_tails cancelled_early sent_again decisions_kept chosen_methods body_mended compiled_within numbered_alike compiles_refused texts_held cancelled_in_turn compiled_at_once sessions_at_once declared_by_calls declared_for_others dropped_in_generics comptime_divides nothing_kept $macos_own}
# Each fixture run as its kind is (macOS's xargs -I takes a command of at
# most 255 bytes, so the choice is a function of its own).
dispatch() {
  case $1 in
    source_graph|adopted_state|namespace_file|jit_expose|held_files|shipped_unit|image_roundtrip|given_back_sources|adopted_panic|adopted_bytes|adopted_reading|host_called|loom_maps|project_namespace_file|loom_faults|other_compiler|adopted_anywhere|state_elf|edits_flat|edits_go_through|without_unit|adopted_rings|exact_tails|loom_counts|operands_edited|memory_kept|comptime_let_go|sessions_at_once|nothing_kept) $1 ;;
    handed_in_order|written_twice|safety_prelude|checker_reports|refutable_default|comptime_resend|deferred_top|comptime_redefined|comptime_overflow|dependents_parity|dependents_cast|tail_calls_told|pointer_calls_told|trait_given_back|bound_declared_again|literals_named|warnings_kept|compile_time_only|accepted_kept|env_texts_allocated|check_error_again|abort_then_overflow|impl_given_back|trait_declared_again|type_ref_written|struct_declared_again|sum_declared_again|edits_kept|reclaimed_names|given_back_dotted|impl_methods_modeled|monomorphs_reported|hoisted_again|hoisted_let_go|comptime_cell|variant_moved|outlives_code|code_given_back|compiles_ended|exit_list_kept|reclaim_chain|host_text_freed|cancelled_place|relayout_given_back|modules_in_text|static_storage|instances_listed|type_ids|settled_layers|rejected_instances|forms_doubled|edited_while_running|monomorphs_listed|exits_registered|exits_at_end|cancelled_deep|comptime_left|ended_inside|large_frames|pointer_tails|cancelled_early|sent_again|decisions_kept|chosen_methods|body_mended|compiled_within|numbered_alike|compiles_refused|texts_held|cancelled_in_turn|compiled_at_once|declared_by_calls|declared_for_others|dropped_in_generics|comptime_divides) own_one $1 ;;
    *) run_one $1 ;;
  esac
  # A state is as large as the program that saved it, over a GB of one with the
  # compiler in it from its source, and a dozen at once filled the disk.
  local saved
  case $1 in
    adopted_state) saved="adopted/adopted.state adopted/other.state" ;;
    namespace_file) saved=ns-app.state ;;
    project_namespace_file) saved=nsp-app.state ;;
    given_back_sources) saved=gb-app.state ;;
    adopted_panic) saved=ap-app.state ;;
    state_elf) saved=elf-app.state ;;
    adopted_bytes) saved="ab-app.state ab-app.other" ;;
    adopted_reading) saved=ar-app.state ;;
    exact_tails) saved=exact-tails/app.state ;;
    held_files) saved=held-app.state ;;
    adopted_rings) saved=rings-app.state ;;
    *) saved="" ;;
  esac
  for s in $saved; do rm -f "$work/$s"; done
}
export -f dispatch
echo "$names" | tr ' ' '\n' | xargs -P "$jobs" -I{} bash -c 'dispatch {}' | sort > "$work/summary"
# A name that said nothing did not run, and is a failure: one dispatched to a
# function there is none of was counted as no test at all.
for name in $names; do
  grep -Eq "^(ok|FAIL|skip) +$name([^a-z0-9_]|\$)" "$work/summary" || echo "FAIL $name: it said nothing, so it did not run" >> "$work/summary"
done
cat "$work/summary"
echo "$(grep -c '^ok' "$work/summary") passed, $(grep -c '^FAIL' "$work/summary") failed"
