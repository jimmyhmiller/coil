#!/usr/bin/env python3
"""The native backend's object is the same bytes for every number of
threads: functions lowered on workers ("parallel lowering"), copies forwarded
in phases on workers, functions compiled in waves on DECLARATIVE_THREADS
threads. A program that cannot be lowered fails with the same first failure
however many threads there are. A trace (DECLARATIVE_TRACE) or a function shown
(DECLARATIVE_SHOW) is whole, with debugging information too."""
from pathlib import Path
import json
import os
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
COMPILER = Path(sys.argv[1] if len(sys.argv) > 1 else os.environ['COIL']).resolve()
BASE = {key: value for key, value in os.environ.items() if not key.startswith(('COIL_', 'DECLARATIVE_'))}
BASE['COIL_LIBRARY_STATE'] = '0'
FUNCTIONS = 400
SPECIALIZED = 16
SPECIALIZERS = 100
CYCLE = 8
WIDE = 6


def program(specialized):
    """A module with enough functions of different shapes (leaves, loops,
    callers of earlier functions, a recursive one) that every worker has work
    and inline templates, emission bodies and cached leaves all occur."""
    lines = ['(module parallel.emission)', '(import "coil.arraylist" :use [ArrayList])',
             '(import "coil.alloc" :use [malloc-allocator])']
    for i in range(FUNCTIONS):
        kind = i % 5
        if i < 3 or kind == 0:
            body = f'(+ (* x {i + 3}) (- (% x {i + 7}) {i}))'
        elif kind == 1:
            body = (f'(let [(mut total) (: {i} i64)]\n'
                    f'    (for [k (range 0 (% x {i % 13 + 5}))] (set! total (+ total (f{i - 1} (+ k x)))))\n'
                    f'    total)')
        elif kind == 2:
            body = f'(if (> x {i}) (f{i - 2} (- x 1)) (+ (f{i // 2} x) (f{i - 1} (+ x 2))))'
        elif kind == 3:
            body = (f'(let [(mut values) (ArrayList::new [i64] (malloc-allocator))\n'
                    f'        (mut total) (: 0 i64)]\n'
                    f'    (for [k (range 0 (+ (% x 7) 3))] (push! (mut values) (f{i - 3} (+ x k))))\n'
                    f'    (for [k (range 0 (len values))] (set! total (+ total (* (get values k) {i % 9 + 1}))))\n'
                    f'    (free! (mut values))\n'
                    f'    total)')
        else:
            body = f'(if (<= x 0) {i} (+ (f{i} (- x 3)) (f{i - 4} x)))'
        lines.append(f'(defn f{i} [(x i64)] (-> i64)\n  {body})')
    extra = []
    if specialized:
        # Small callees called with many different literals spend the inline
        # registry's specialization attempts, after which finalization moves
        # to worker threads; a call cycle gives it definitions that are
        # finalized before some of their callees.
        for j in range(SPECIALIZED):
            lines.append(f'(defn g{j} [(x i64) (k i64)] (-> i64)\n'
                         f'  (if (= k {j}) (+ x {j + 1}) (if (> k {j + 40}) (* x k) (- x k))))')
        for i in range(SPECIALIZERS):
            lines.append(f'(defn h{i} [(x i64)] (-> i64)\n'
                         f'  (+ (g{i % SPECIALIZED} x {i}) (g{(i + 5) % SPECIALIZED} x {i + 1000})))')
            extra.append(f'(h{i} {i % 7})')
        for i in range(CYCLE):
            lines.append(f'(defn c{i} [(x i64)] (-> i64)\n'
                         f'  (if (<= x 0) {i}\n'
                         f'      (+ (c{(i + 1) % CYCLE} (- x 1)) (f{i * 7} x) (g{i} x 3) (h{i} x))))')
            extra.append(f'(c{i} {i + 9})')
        # Functions that are never templates and are the first to need a
        # runtime routine (wide division): a planning worker cannot create its
        # assembler symbol, so their bodies are prepared again at the commit.
        for i in range(WIDE):
            lines.append(f'(defn w{i} :inline (Never) [(x i64) (d i64)] (-> i64)\n'
                         f'  (let [n (+ (cast i128 x) {i + 2}) q (/ n (cast i128 (+ d {i + 3})))]\n'
                         f'    (+ (cast i64 q) (c{i % CYCLE} 2))))')
            extra.append(f'(w{i} {i + 100} {i})')
        # The same for template candidates, which workers adapt during
        # template preparation, with another routine (unsigned remainder).
        for i in range(WIDE):
            lines.append(f'(defn v{i} [(x i64) (d i64)] (-> i64)\n'
                         f'  (cast i64 (% (+ (cast u128 x) {i + 5}) (cast u128 (+ d {i + 7})))))')
            extra.append(f'(v{i} {i + 50} {i})')
    lines.append('(defn main [] (-> i64)\n  (let [(mut total) (: 0 i64)]\n'
                 + ''.join(f'    (set! total (+ total (f{i} {i % 11})))\n'
                           for i in range(FUNCTIONS))
                 + ''.join(f'    (set! total (+ total {call}))\n' for call in extra)
                 + '    (println "{}" total)\n    0))')
    return '\n'.join(lines) + '\n'


def events_program():
    """Functions whose lowering makes module symbols and data: string
    literals (some shared between functions), static cells with and without
    an initializer, method tables of trait objects, function pointers,
    runtime imports (some under names lowering composes), and reads of a
    constant def. Their numbering and the
    data's layout follow lowering order, and which functions exist at all
    follows what earlier ones refer to (a method reached only through a
    method table, a function reached only through a pointer)."""
    lines = ['(module parallel.events)', '(import "coil.primitive" :as primitive)',
             '(import "coil.math" :as math)',
             '(deftrait Shape [Self] (area [(self (ptr Self))] (-> i64)))',
             '(def scale (: 7 i64))']
    for i in range(24):
        lines.append(f'(defstruct S{i} [(side i64)])')
        lines.append(f'(impl Shape S{i} (area [(self (ptr S{i}))] (-> i64)\n'
                     f'  (+ (* (.side self) {i + 2}) (len "area of shape {i % 5}"))))')
    lines.append('(defn measure [(shape (dyn Shape))] (-> i64) (area shape))')
    for i in range(240):
        kind = i % 8
        if i < 4 or kind == 0:
            body = f'(+ x (len "text {i % 17}") (len "only in g{i}") scale)'
        elif kind == 1:
            body = (f'(let [cell (primitive/alloc-static i64)]\n'
                    f'    (store! cell (+ (load cell) x {i}))\n'
                    f'    (+ (load cell) (g{i - 1} x)))')
        elif kind == 2:
            body = (f'(let [(mut shape) (S{i % 24} :side x)]\n'
                    f'    (+ (measure (mut shape)) (g{i - 2} (+ x 1))))')
        elif kind == 3:
            body = (f'(let [target (primitive/fnptr-of g{i - 3})]\n'
                    f'    (+ (call-ptr target x) (len "text {i % 17}")))')
        elif kind == 4:
            body = (f'(let [y (cast f64 (+ x {i}))]\n'
                    f'    (+ (cast i64 (primitive/frem y 7.5)) (cast i64 (math/log2 (math/log (+ y 3.0))))\n'
                    f'       (g{i // 2} x)))')
        elif kind == 5:
            body = (f'(let [cell (primitive/alloc-static i64 {i})]\n'
                    f'    (+ (load cell) (* scale (g{i - 5} x))))')
        elif kind == 6:
            body = (f'(let [(mut first) (S{(i * 7) % 24} :side (+ x 2))\n'
                    f'        (mut second) (S{(i * 5) % 24} :side x)]\n'
                    f'    (+ (measure (mut first)) (measure (mut second)) (len "two shapes")))')
        else:
            body = f'(if (<= x 0) (len "base {i}") (+ (g{i} (- x 2)) (g{i - 4} x)))'
        lines.append(f'(defn g{i} [(x i64)] (-> i64)\n  {body})')
    lines.append('(defn main [] (-> i64)\n  (let [(mut total) (: 0 i64)]\n'
                 + ''.join(f'    (set! total (+ total (g{i} {i % 9})))\n'
                           for i in range(239, -1, -7))
                 + '    (println "{}" total)\n    0))')
    return '\n'.join(lines) + '\n'


def two_storages(symbol):
    """A body that cannot be lowered, whichever thread has it: it defines SYMBOL
    twice, beginning otherwise."""
    return (f'(+ x (load (primitive/alloc-static i64 :as "{symbol}"))\n'
            f'     (load (primitive/alloc-static i64 5 :as "{symbol}")))')


def failing_program():
    """Many functions that lower, and three that each give one C symbol two
    storages laid out differently, which passes the checker and cannot be
    lowered. Lowering stops at the first of them in lowering order, whichever
    thread meets one first."""
    lines = ['(module parallel.failure)', '(import "coil.primitive" :as primitive)']
    for i in range(160):
        if i in (41, 97, 133):
            body = two_storages(f'parallel_failure_{i}')
        elif i < 2:
            body = f'(+ x {i})'
        else:
            body = f'(+ (h{i - 1} x) (h{i // 2} (+ x {i})) (len "h{i}"))'
        lines.append(f'(defn h{i} [(x i64)] (-> i64)\n  {body})')
    lines.append('(defn main [] (-> i64) (println "{}" (h159 3)) 0)')
    return '\n'.join(lines) + '\n'


def failing_static_program():
    """A function (k90, lowered after k37) that names static storage an earlier
    one already defined, which begins otherwise, and then defines another twice
    itself. Lowered serially it stops at the first name, which it reaches first;
    a worker cannot see k37's (the module is not its to read) and stops at its
    own two, so the backend thread must still report the first."""
    lines = ['(module parallel.failure-static)', '(import "coil.primitive" :as primitive)']
    for i in range(120):
        if i == 37:
            body = ('(let [cell (primitive/alloc-static i64 :as "parallel_failure_cell")]\n'
                    f'    (+ (load cell) (k{i - 1} x)))')
        elif i == 90:
            body = ('(let [cell (primitive/alloc-static i64 5 :as "parallel_failure_cell")]\n'
                    f'    (+ (load cell) {two_storages("parallel_failure_own")}))')
        elif i < 2:
            body = f'(+ x {i})'
        else:
            body = f'(+ (k{i - 1} x) (k{i // 2} (+ x {i})) (len "k{i}"))'
        lines.append(f'(defn k{i} [(x i64)] (-> i64)\n  {body})')
    lines.append('(defn main [] (-> i64) (println "{}" (k119 3)) 0)')
    return '\n'.join(lines) + '\n'


def failing_named_program():
    """Functions that name one C symbol's storage: k37 and k60 alike, which is
    the same storage, and k90 with another initial value, which is refused.
    Whichever thread lowers k90, the refusal needs what k37 laid out."""
    lines = ['(module parallel.failure-named)', '(import "coil.primitive" :as primitive)']
    for i in range(120):
        if i in (37, 60, 90):
            value = 9 if i == 90 else 5
            body = (f'(let [cell (primitive/alloc-static i64 {value} :as "parallel_named_cell")]\n'
                    f'    (+ (load cell) (k{i - 1} x)))')
        elif i < 2:
            body = f'(+ x {i})'
        else:
            body = f'(+ (k{i - 1} x) (k{i - 2} {i}))'
        lines.append(f'(defn k{i} [(x i64)] (-> i64)\n  {body})')
    lines.append('(defn main [] (-> i64) (k119 1))')
    return '\n'.join(lines) + '\n'


# The program compiled whole, and each function alone, for a debugger.
WHOLE = ('-O3', '--no-debug')
ALONE = [('-O2', '-g'), ('-O3', '-g')]


def emit(source, output, settings, expect=0, how=WHOLE):
    result = subprocess.run([str(COMPILER), 'emit-obj', str(source), '--backend', 'native',
                             *how, '-o', str(output)],
                            cwd=ROOT, env=dict(BASE, **settings),
                            capture_output=True, text=True, timeout=600)
    if expect == 0:
        assert result.returncode == 0, f'{settings}: {result.stdout}{result.stderr}'
    else:
        assert result.returncode != 0, f'{settings}: accepted'
    return result.stderr


with tempfile.TemporaryDirectory(prefix='native-backend-threads-') as temporary:
    directory = Path(temporary)
    generated = directory / 'generated.coil'
    generated.write_text(program(False))
    closing = directory / 'closing.coil'
    closing.write_text(program(True))
    events = directory / 'events.coil'
    events.write_text(events_program())
    for source in [generated, closing, events, ROOT / 'tests/cli/stogir-live-emission.coil',
                   ROOT / 'tests/backend/stogir-shim-calls.coil']:
        serial = directory / 'serial.o'
        # The shims are machine code for AArch64: built for it on every host.
        how = ('-O3', '--no-debug') + (('--target', 'aarch64-apple-darwin') if source.name == 'stogir-shim-calls.coil' else ())
        emit(source, serial, {'COIL_NATIVE_SERIAL': '1', 'DECLARATIVE_THREADS': '1'}, how=how)
        expected = serial.read_bytes()
        assert expected, 'empty object'
        settings = [{'DECLARATIVE_THREADS': str(n)} for n in (1, 2, 3, 8, 16)]
        # The default thread count, and the serial switch with a thread count.
        settings += [{}, {'COIL_NATIVE_SERIAL': '1'}, {'COIL_NATIVE_SERIAL': '1', 'DECLARATIVE_THREADS': '8'}]
        for setting in settings:
            # Repetitions give scheduling a chance to differ.
            for attempt in range(1 if setting.get('DECLARATIVE_THREADS') == '1' else 4):
                output = directory / 'threads.o'
                emit(source, output, setting, how=how)
                assert output.read_bytes() == expected, \
                    f'{source.name}: object differs under {setting} (attempt {attempt})'
    # With debugging information too.
    for how in [('-O2', '-g'), ('-O3', '-g', '--target', 'x86_64-unknown-linux-gnu')]:
        emit(generated, serial, {'COIL_NATIVE_SERIAL': '1'}, how=how)
        for attempt in range(4):
            emit(generated, directory / 'threads.o', {}, how=how)
            assert (directory / 'threads.o').read_bytes() == serial.read_bytes(), f'{how}: object differs (attempt {attempt})'
    for source in [closing, events]:
        for how in ALONE:
            emit(source, serial, {'COIL_NATIVE_SERIAL': '1'}, how=how)
            for setting in [{'DECLARATIVE_THREADS': '2'}, {'DECLARATIVE_THREADS': '8'}, {}]:
                for attempt in range(2):
                    emit(source, directory / 'threads.o', setting, how=how)
                    assert (directory / 'threads.o').read_bytes() == serial.read_bytes(), \
                        f'{source.name}: object differs under {how} {setting} (attempt {attempt})'
    # There is one tracer, and what is shown is written as it is made: both keep to one thread.
    command = [str(COMPILER), 'emit-obj', str(generated), '--backend', 'native', '-O2', '-g']
    for target in ['aarch64-apple-darwin', 'x86_64-unknown-linux-gnu']:
        def told(threads, name, value):
            result = subprocess.run(command + ['--target', target, '-o', str(directory / 'told.o')], cwd=ROOT,
                                    env=dict(BASE, **threads, **{name: value}), capture_output=True, text=True, timeout=600)
            assert result.returncode == 0, f'{target} {name}: {result.returncode}: {result.stdout[-2000:]}{result.stderr[-2000:]}'
            return result.stdout
        def traced(threads):
            path = directory / 'trace.json'
            path.unlink(missing_ok=True)
            told(threads, 'DECLARATIVE_TRACE', str(path))
            events = [json.loads(line) for line in path.read_text().splitlines()]
            return [e['name'] for e in events if e['e'] == 'function'], len(events)
        serial = traced({'COIL_NATIVE_SERIAL': '1'})
        # Every function of the program, by its name, and none it does not have.
        ours = {name for name in serial[0] if name.startswith('parallel.emission.f')}
        assert ours == {f'parallel.emission.f{i}' for i in range(FUNCTIONS)}, f'{target}: {len(ours)} functions traced'
        # Names are read as they are written: one whose memory is gone is other bytes.
        unreadable = [name for name in serial[0] if not name or not name.isascii() or not name.isprintable()]
        assert not unreadable, f'{target}: functions traced without a name: {unreadable[:5]}'
        assert traced({}) == serial, f'{target}: the trace differs from one made on one thread'
        shown = told({'COIL_NATIVE_SERIAL': '1'}, 'DECLARATIVE_SHOW', 'parallel.emission.f3')
        # As it is built: it is in place of every call of it, so is not compiled by itself.
        assert 'parallel.emission.f3 as built' in shown, f'{target}: nothing is shown: {shown[-500:]}'
        assert told({}, 'DECLARATIVE_SHOW', 'parallel.emission.f3') == shown, f'{target}: what is shown differs'
    # A function that cannot be lowered: the failure reported is the first in
    # lowering order, on every path and in every run.
    for name, text, marker in [('failing', failing_program(), "C symbol 'parallel_failure_"),
                               ('failing-static', failing_static_program(),
                                "C symbol 'parallel_failure_cell' names two statics that are laid out differently"),
                               ('failing-named', failing_named_program(),
                                "C symbol 'parallel_named_cell' names two statics")]:
        failing = directory / f'{name}.coil'
        failing.write_text(text)
        # What failed, without the stack of the thread that says so.
        def failure(setting, how):
            return emit(failing, directory / 'failing.o', setting, expect=1, how=how).split('stack trace:')[0]
        for how in [WHOLE, *ALONE]:
            expected_failure = failure({'COIL_NATIVE_SERIAL': '1'}, how)
            assert marker in expected_failure, expected_failure
            for setting in [{'DECLARATIVE_THREADS': str(n)} for n in (2, 3, 8, 16)] + [{}]:
                for attempt in range(6 if how is WHOLE else 2):
                    message = failure(setting, how)
                    assert message == expected_failure, \
                        (f'{name}: failure differs under {how} {setting} (attempt {attempt}):\n'
                         f'{message}\nserial:\n{expected_failure}')
    for invalid in ['many', '']:
        message = emit(generated, directory / 'invalid.o', {'DECLARATIVE_THREADS': invalid}, expect=1)
        assert 'DECLARATIVE_THREADS' in message, message
print('native backend threads: identical objects at every thread count: PASS')
