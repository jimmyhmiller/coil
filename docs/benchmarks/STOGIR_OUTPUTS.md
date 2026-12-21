# Stogir and Coil output measurements

Across eleven programs, direct Wasm took 14–19% less time to build than
LLVM at both widths, by the geometric mean of paired ratios.
At O3 the workload determined which module ran faster. In the wasm32
comparison, direct `slicesum` ran in 60.1 ms against LLVM's 81.3 ms.
For `structcall` LLVM evaluated the loop at compile time and cut the
end-to-end run to 16.2 ms against 65.0 ms. LLVM typically produced
smaller optimized modules. The [raw data](stogir-outputs/) includes
every timed trial.

## Choosing a backend

The first table compares the native x86-64 writer or the direct Wasm
writer to LLVM using the same self-hosted compiler. A value below 1
favors the first backend. For example, at wasm32 O3 the direct writer used
80.9% of LLVM's build time and produced 27.2% more bytes. Across the
same programs the run time ratio was 0.955. The relative speed varied
substantially by program.

| Native or direct / LLVM | Build ratio | Bytes ratio | Run ratio |
| --- | ---: | ---: | ---: |
| host O0 | 0.987× | 1.000× | 0.942× |
| host O1 | 0.955× | 1.063× | 2.328× |
| host O2 | 0.963× | 0.999× | 1.736× |
| host O3 | 0.954× | 0.999× | 1.756× |
| wasm32 O0 | 0.863× | 0.892× | 1.207× |
| wasm32 O1 | 0.817× | 1.123× | 1.585× |
| wasm32 O2 | 0.811× | 1.168× | 1.063× |
| wasm32 O3 | 0.809× | 1.272× | 0.955× |
| wasm64 O0 | 0.862× | 0.863× | 1.164× |
| wasm64 O1 | 0.822× | 1.100× | 1.559× |
| wasm64 O2 | 0.814× | 1.156× | 1.085× |
| wasm64 O3 | 0.812× | 1.260× | 0.955× |

Adding the medians across all eleven sources gives larger programs
more weight. At wasm32 O3 that put the direct writer at 79.6% of
LLVM's total build time and 84.3% of total run time. The direct modules
totaled 34,607 bytes and the LLVM modules 18,813 bytes. The JSON parser
alone accounts for over 13 KiB of the difference.

The absolute medians below show how much the averages depend on the
workload. All are O3. Each pair lists native or direct first and LLVM
second. Times include process startup.

| Program | Target | Build ms | Bytes | Run ms |
| --- | --- | ---: | ---: | ---: |
| `loop` | host | 175.5 / 180.5 | 15,800 / 15,776 | 248.17 / 49.15 |
| `structcall` | host | 173.6 / 180.4 | 15,800 / 15,776 | 68.16 / 0.75 |
| `json_tape` | host | 226.7 / 264.7 | 26,792 / 27,112 | 18.86 / 19.20 |
| `loop` | wasm32 | 178.0 / 210.9 | 433 / 575 | 21.70 / 65.35 |
| `slicesum` | wasm32 | 180.1 / 215.7 | 1,360 / 768 | 60.11 / 81.33 |
| `structcall` | wasm32 | 182.0 / 212.1 | 917 / 445 | 65.00 / 16.21 |
| `genreduce` | wasm32 | 177.7 / 213.4 | 966 / 769 | 60.73 / 80.83 |
| `json_tape` | wasm32 | 215.8 / 393.8 | 25,942 / 12,248 | 70.89 / 51.41 |
| `slicesum` | wasm64 | 178.1 / 212.5 | 1,337 / 763 | 60.57 / 82.53 |
| `json_tape` | wasm64 | 214.1 / 389.6 | 25,207 / 12,149 | 76.69 / 58.93 |

### What changed in the generated code

- For `structcall`, LLVM's wasm32 `main` contains the constant
  `662921403052298880`. On x86-64 LLVM passes the same constant to
  `printf`. The shared LLVM printer keeps full-width parameters usable
  by the loop optimizer. Direct Wasm still executes the multiply and
  add operations and groups iterations to reduce loop overhead.
- `slicesum` adds 200 million elements from a circular buffer. In the
  direct wasm32 loop the unsigned guard protects a group of eight loads
  at O2 and sixteen at O3, the latter at offsets 0 through 120.
  The LLVM writer keeps address calculations as pointers when only
  the address is observed. The optimized loop uses four scalar loads.
  The final LLVM code is still slower here than the historical code.
- LLVM now recognizes exhaustive switch defaults and emits a bare
  `unreachable` after calls declared to diverge. The printer keeps explicit traps
  and observable calls. A shared default retains its guard. The resulting
  wasm32 LLVM O2 `json_tape` is 11,962 bytes compared with 11,758
  for the baseline.

Inspect the binaries retained by the commands below with

```sh
wasm-tools print "$samples/programs/wasm32-wasm-O3/slicesum.wasm"
wasm-tools print "$samples/programs/wasm32-llvm-O3/structcall.wasm"
llvm-objdump -d --disassemble-symbols=main "$samples/programs/host-llvm-O3/structcall"
```

### Removing names and unused code

The default modules retain function names even with `--no-debug`.
The stripped series enables `--wasm-strip` on both paths. The direct
backend can remove otherwise unused internal functions left by
inlining. LLVM uses the linker's stripping option.

| Stripped / default | Build ratio | Bytes ratio | Run ratio |
| --- | ---: | ---: | ---: |
| wasm32 wasm O2 | 1.011× | 0.816× | 1.037× |
| wasm32 wasm O3 | 0.999× | 0.831× | 1.036× |
| wasm32 llvm O2 | 1.006× | 0.619× | 1.014× |
| wasm32 llvm O3 | 1.002× | 0.621× | 1.017× |
| wasm64 wasm O2 | 1.009× | 0.818× | 1.024× |
| wasm64 wasm O3 | 1.011× | 0.832× | 1.005× |
| wasm64 llvm O2 | 1.011× | 0.611× | 1.012× |
| wasm64 llvm O3 | 1.013× | 0.611× | 0.988× |

## Comparing with the historical compiler

For these tables both compilers were built by the same stage-zero
compiler. Each uses its own standard library. The input programs,
host environment and versions of LLVM, Node and the linker are fixed.

All 44 native executables matched byte for byte. This makes variation
in native execution time a useful indication of measurement noise.
At each of O1, O2 and O3, eight of eleven x86-64 LLVM executables also
matched. The differing binaries were `slicesum`, `regex_literal` and
`json_tape`. At O0 none of the eleven LLVM files were identical.

| Host, current / baseline | Build ratio | Bytes ratio | Run ratio |
| --- | ---: | ---: | ---: |
| native O0 | 1.009× | 1.000× | 0.990× |
| native O1 | 1.004× | 1.000× | 1.000× |
| native O2 | 1.001× | 1.000× | 0.990× |
| native O3 | 1.005× | 1.000× | 0.996× |
| llvm O0 | 1.003× | 1.000× | 0.975× |
| llvm O1 | 1.003× | 1.000× | 1.005× |
| llvm O2 | 1.004× | 1.000× | 1.006× |
| llvm O3 | 1.006× | 1.000× | 1.010× |

The earlier compiler had only the LLVM Wasm route. Its O0 builds of
`loop`, `float`, `structcall`, `genreduce`, `slicesum` and `memory`
overflowed the call stack at both widths in Node. No time is assigned
to a failed run. The O0 baseline rows therefore compare the five
programs that ran. The current writers ran all eleven at O0. All higher
levels use eleven paired results. The current LLVM modules enable
tail calls and SIMD. The previous modules did not request either feature.

| LLVM Wasm / baseline LLVM | Build ratio | Bytes ratio | Run ratio |
| --- | ---: | ---: | ---: |
| wasm32 O0 (5) | 1.020× | 1.009× | 0.971× |
| wasm32 O1 (11) | 1.011× | 1.032× | 0.991× |
| wasm32 O2 (11) | 1.016× | 1.083× | 1.007× |
| wasm32 O3 (11) | 1.012× | 1.082× | 1.007× |
| wasm64 O0 (5) | 1.007× | 1.008× | 1.041× |
| wasm64 O1 (11) | 1.013× | 1.025× | 1.005× |
| wasm64 O2 (11) | 1.016× | 1.080× | 1.033× |
| wasm64 O3 (11) | 1.016× | 1.079× | 1.022× |

| Direct Wasm / baseline LLVM | Build ratio | Bytes ratio | Run ratio |
| --- | ---: | ---: | ---: |
| wasm32 O0 (5) | 0.877× | 0.922× | 1.088× |
| wasm32 O1 (11) | 0.828× | 1.159× | 1.592× |
| wasm32 O2 (11) | 0.825× | 1.265× | 1.065× |
| wasm32 O3 (11) | 0.823× | 1.376× | 0.978× |
| wasm64 O0 (5) | 0.871× | 0.895× | 1.094× |
| wasm64 O1 (11) | 0.831× | 1.127× | 1.576× |
| wasm64 O2 (11) | 0.828× | 1.248× | 1.103× |
| wasm64 O3 (11) | 0.822× | 1.359× | 0.975× |

For wasm32 O3 the two reductions moved in different directions on LLVM.
`slicesum` took 82.3 ms versus the older 70.1 ms. `genreduce` took 82.1 ms
versus 93.5 ms. Direct Wasm took 61.6 ms and 61.2 ms respectively in the
same paired run. The size increase for current LLVM includes the
feature declarations and, in these examples, vector initialization code.

### Longer JSON runs

This run uses the same 1,800-record input, ten times as many parses per
process and 21 executions per condition. On the host, O3 LLVM took
183.5 ms against the earlier 170.4 ms, about 8% slower. At O2 the gap
was 5%. The native results were within 1%. The aggregate host comparison
above includes very small programs, so it can hide this difference.

On wasm32 O3 the direct module took 490.3 ms versus 312.4 ms for LLVM.
For repeated parsing this cost dominates the one-time build advantage
of the direct writer. Times in the table are median milliseconds per
invocation.

| Target | Level | Native or direct | LLVM | Baseline native | Baseline LLVM |
| --- | --- | ---: | ---: | ---: | ---: |
| host | 2 | 172.4 | 192.1 | 172.7 | 182.9 |
| host | 3 | 173.2 | 183.5 | 172.8 | 170.4 |
| wasm32 | 2 | 546.1 | 312.4 | — | 296.5 |
| wasm32 | 3 | 490.3 | 312.4 | — | 301.9 |
| wasm64 | 2 | 581.9 | 344.7 | — | 316.5 |
| wasm64 | 3 | 525.3 | 341.1 | — | 320.2 |

## What the measurements include

These are wall-clock samples from one shared Linux x86-64 system with an
AMD Ryzen AI MAX+ 395, glibc 2.39, LLVM 21.1.8, wasm-ld 20.1.8, Node
24.12.0 and wasm-tools 1.263.0. The program comparisons ran on
CPUs 8–15. The extended JSON run used CPU 12. Other tests were running
on the machine. Small changes, especially in startup, can be noise. Treat
each ratio as a description of this run. See the [individual
samples](stogir-outputs/).

The _programs_ series uses a compiler that rebuilt itself to a byte-for-byte
object fixed point. Each build starts a fresh Coil process, checks the
backend selection and emits a complete executable or module. It includes
reading and checking the source, lowering, optimizing, emitting and any
link step. All builds use `--no-debug`. Output size is the final file
length in bytes. Each backend writes the same basename in its own
directory because `wasm-ld` records that name. The _stripped_ series
adds `--wasm-strip` to both Wasm routes. Each execution starts the native executable or starts Node with
the standalone host. That includes engine startup, compilation, host
imports and I/O. These are end-to-end times. A very short program can
spend most of its time starting up.

The eleven programs in [src/benchmarks](../../src/benchmarks/) exercise
loops, floating point, aggregate calls, generic and slice reductions,
memory, recursion, two regex engines and JSON parsing. `json_tape` reads
1,800 UTF-8 records and traverses the input 200 times. It must print
`3240200`. The harness checks every result, including high integer bits
and the full printed floating-point value, and validates each final Wasm
module with `wasm-tools validate` outside the timed interval. The file
and iteration count are identical on all routes.

The first five series cover 756 conditions, 2,268 builds and 3,780
executions. For each condition the harness alternates backend order,
compares medians of three builds and five runs on the same input,
and uses the size of the last successful build. Each summary entry is
the geometric mean of those paired ratios, giving each source equal
weight. A ratio below one favors the first entry.
For the ratio of total times across the suite use `--totals`. That gives
expensive programs more influence.

The sixth series repeats just `json_tape` with the two candidate
compilers, O2 and O3, the same records and 2,000 parses per fresh
process. It checks `32402000`. That adds 20 conditions, 60 builds and
420 executions with 21 runs per condition. The table reports the
median runtime for each condition.

## Reproducing the program measurements

The measured Coil revision is `17e1b82097ed16b89f0862691b2797d4fa99b401` with Stogir
`a574a596cc95712e79ad88348ea8f876d0f341f4`. The comparison starts at
Coil `3d6cda5cb5a28cc15b2368ce42b96150221aca5d` with Stogir
`ee17aaf7ef0e2568131f17f5e95678a8bd221d95`. Keep each checkout with
its own standard library and pinned Stogir. Use the same bundled curl
build for both and the same stage-zero compiler on PATH for the two
candidate builds (here `ddd76b6e8856`). In each checkout run

```sh
COIL_STDLIB="$PWD/src/stdlib" python3 scripts/dev.py build candidate --output build/bin/compare/coil
build/bin/compare/coil --version
build/bin/compare/coil --print-stdlib-path
```

Use the candidate paths for `old` and `candidate` below. Run the other
commands from the measured checkout with the benchmark scripts from this
report. Build `full` with `python3 scripts/dev.py build full --no-install`.
Leave `COIL_STDLIB` unset for the actual measurements so each executable
uses its paired SDK. For all 240 overlapping conditions from the first
five series the current candidate and the self-hosted compiler produced
identical files. The baseline has no `--print-backend` flag, so the
harness explicitly requests the backend and records that limitation in
the JSON. These runs all use the current standalone Node host and
benchmark sources. The sources use pointer-width allocation sizes and
64-bit `printf` formats, including when Wasm C `long` is 32 bits.

```sh
unset COIL_STDLIB
old=/absolute/path/to/old/build/bin/compare/coil
candidate="$PWD/build/bin/compare/coil"
full="$PWD/build/bin/coil"
samples=$(mktemp -d)
measure_output_sample() {
    compiler=$1
    series=$2
    shift 2
    taskset --cpu-list "${CPUS:-8-15}" python3 scripts/benchmarks/outputs.py \
        --compiler "$compiler" --builds 3 --runs "${RUNS:-5}" --keep "$samples/$series" \
        --csv "$samples/$series.csv" --json "$samples/$series.json" "$@"
}
measure_output_sample "$candidate" baseline --levels 0 1 2 3 --targets host --baseline-host "$old"
measure_output_sample "$candidate" wasm-baseline --levels 1 2 3 --targets wasm32 wasm64 --baseline-wasm "$old"
measure_output_sample "$candidate" wasm-o0-baseline --levels 0 --targets wasm32 wasm64 \
    --programs fib tak regex_literal regex_nfa json_tape --baseline-wasm "$old"
measure_output_sample "$full" programs --levels 0 1 2 3
measure_output_sample "$full" stripped --levels 2 3 --targets wasm32 wasm64 --wasm-strip
CPUS=12 RUNS=21 measure_output_sample "$candidate" tape --levels 2 3 \
    --programs json_tape --tape-iterations 2000 --baseline-host "$old" --baseline-wasm "$old"
python3 scripts/benchmarks/outputs-report.py "$samples" --details
```

Change the CPU list to suit the machine. To reproduce a baseline failure
run `measure_output_sample "$candidate" failing-loop --levels 0 --targets
wasm32 --programs loop --baseline-wasm "$old"`. The harness stops on a
nonzero exit.

To check the recorded data directly, use `docs/benchmarks/stogir-outputs`
in place of `"$samples"` on the last line. The report checks for
complete pairs, successful results, finite positive timings and valid
sizes.

## Checking independence from LLVM

The self-hosted LLVM-free compiler produced the same 132 direct modules
byte for byte with an empty tool search path. This covers every program,
optimization level and width, including stripped O2 and O3 modules. Each
output passed validation and execution. The compiler itself linked only
the system loader and libc on this host.

To repeat the byte comparison after the commands above, build
`build/bin/coil-nollvm` as described in [Bootstrapping](../reference/BOOTSTRAP.md).
The standalone sources are copied out of the package to avoid running
Git for dependency resolution. Run this in Bash or Zsh from the Coil root.

```sh
compiler="$PWD/build/bin/coil-nollvm"
sources="$PWD/src/benchmarks"
work=$(mktemp -d)
(
    set -e
    cd "$work"
    for file in "$samples"/{programs,stripped}/wasm*-wasm-O?/*.wasm; do
        target=$(basename "$(dirname "$file")")
        name=$(basename "$file" .wasm)
        cp "$sources/$name.coil" .
        strip_flags=()
        case "$file" in */stripped/*) strip_flags+=(--wasm-strip) ;; esac
        PATH=/nonexistent LLVM_CONFIG=/nonexistent "$compiler" build "$name.coil" \
            --target "${target%%-*}" "-${target##*-}" --no-debug "${strip_flags[@]}" -o "$name.wasm"
        wasm-tools validate "$name.wasm"
        cmp "$name.wasm" "$file"
    done
)
```

## Public Stogir object API

The [object samples](stogir-outputs/objects.json) isolate a different
part of compilation. Each trial generates a fresh module containing
the same 250 CIR functions, seeds 1–250. The driver times target
resolution and compilation separately, then checks the object by
linking and executing against the interpreter. Generation, the
interpreter, writing the object, linking and execution are outside both
timers. This standalone client uses external LLVM tools, so tool startup,
verification and optimization are included. Coil's LLVM path runs in
process. The timings for those two workflows answer different questions.

At O2, the medians of five trials per backend were

| Target | Backend | Resolve ms | Compile ms | Object bytes |
| --- | --- | ---: | ---: | ---: |
| x86-64 Linux | native | 0.0170 | 556.4 | 559,528 |
| x86-64 Linux | LLVM | 21.4440 | 2,772.3 | 515,416 |
| wasm32 | direct | 0.0077 | 28.4 | 765,284 |
| wasm32 | LLVM | 19.6749 | 2,181.9 | 360,270 |
| wasm64 | direct | 0.0142 | 28.5 | 755,549 |
| wasm64 | LLVM | 20.2957 | 2,140.5 | 358,361 |

For these generated functions the direct objects are just over twice
the size of the LLVM objects. This includes relocations and linking
metadata. The linked program and stripped module comparisons above
measure what a user would distribute.

To repeat the 120 trials, in the pinned Stogir checkout with the Coil
compiler named by its `coil` file in `$seed`, run

```sh
taskset --cpu-list 8-15 python3 tools/benchmark-outputs.py "$seed" \
    --count 250 --trials 5 --levels 0 1 2 3 --json "$samples/objects.json"
```

When `objects.json` is present, the same `outputs-report.py` command
checks the object measurements and prints medians at every level.
