#!/usr/bin/env python3
"""From -O1 the native backend's code is the same with debugging information
(-g) as without (--no-debug), byte for byte, for both machines: over the runtime
corpus, among whose programs are some the compiler makes an entry for, of which
code is in place of a call that is in no source. And what it says of the code is
valid DWARF, where there is an llvm-dwarfdump (or dwarfdump) to tell. So it is on
this machine in a program linked with C whose debugging information is DWARF 4, where
some functions were dropped by the linker, and gdb, where there is one, shows both
languages' variables.
    native-backend-debug-code.py COMPILER [FILE.coil ...]"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import os
import shutil
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
COMPILER = Path(sys.argv[1] if len(sys.argv) > 1 else os.environ['COIL']).resolve()
PROGRAMS = [Path(f).resolve() for f in sys.argv[2:]] or sorted((ROOT / 'tests/corpus').glob('*.coil'))
DWARFDUMP = os.environ.get('DWARFDUMP') or shutil.which('llvm-dwarfdump') or shutil.which('dwarfdump')
TARGETS = ['aarch64-apple-darwin', 'x86_64-unknown-linux-gnu']


def code(path):
    """The bytes of an object's code: of 64 bits, Mach-O's text section, or all of ELF's, a function's each."""
    data = path.read_bytes()
    if data[:4] == b'\x7fELF':
        at, = struct.unpack_from('<Q', data, 40)
        size, count, names = struct.unpack_from('<HHH', data, 58)
        header = lambda k: struct.unpack_from('<IIQQQQI', data, at + size * k)
        # More than 0xff00 sections: how many, and which has the names, is in the first.
        count = count or header(0)[5]
        names = header(0)[6] if names == 0xffff else names
        strings = header(names)[4]
        text = []
        for name, kind, _, _, offset, length, _ in map(header, range(count)):
            named = data[strings + name:data.index(b'\0', strings + name)]
            if kind == 1 and (named == b'.text' or named.startswith(b'.text.')):
                text += [named, data[offset:offset + length]]
        if text:
            return b'\0'.join(text)
    elif data[:4] == b'\xcf\xfa\xed\xfe':
        commands, = struct.unpack_from('<I', data, 16)
        at = 32
        for _ in range(commands):
            command, size = struct.unpack_from('<II', data, at)
            if command == 0x19:
                for k in range(struct.unpack_from('<I', data, at + 64)[0]):
                    section = at + 72 + 80 * k
                    if data[section:section + 16].rstrip(b'\0') == b'__text':
                        length, offset = struct.unpack_from('<QI', data, section + 40)
                        return data[offset:offset + length]
            at += size
    raise AssertionError(f'{path}: no text section')


def differs(job):
    """What is wrong with one program at one level for one target, or None."""
    source, level, target, directory = job
    made = []
    for how in ('-g', '--no-debug'):
        output = directory / f'{source.stem}{level}{how}-{target}.o'
        result = subprocess.run([str(COMPILER), 'emit-obj', str(source), '--backend', 'native', '--no-safety', level, how,
                                 '--target', target, '-o', str(output)],
                                cwd=ROOT, capture_output=True, text=True, timeout=600)
        if how == '-g' and result.returncode == 0 and DWARFDUMP:
            verified = subprocess.run([DWARFDUMP, '--verify', str(output)], capture_output=True, text=True, timeout=600)
            errors = [line for line in (verified.stdout + verified.stderr).splitlines() if line.startswith('error')]
            if verified.returncode or errors:
                return f'{source.name} {level} {target}: not valid: ' + '; '.join(errors[:5])
        made.append(code(output) if result.returncode == 0 else result.stdout + result.stderr)
    with_debug, without = made
    where = f'{source.name} {level} {target}'
    if isinstance(without, str):
        # Machine code is for one machine: such a program is no program for the other.
        assert 'is machine code for' in without and isinstance(with_debug, str), f'{where}: {without[-1500:]}'
        return None
    if isinstance(with_debug, str):
        return f'{where}: fails with -g alone: {with_debug[:1500]}'
    assert without, f'{where}: no code'
    if with_debug != without:
        first = next((k for k, (a, b) in enumerate(zip(with_debug, without)) if a != b), min(len(with_debug), len(without)))
        return f'{where}: {len(with_debug)} bytes of code with -g, {len(without)} without; the first that differs is at {first:#x}'
    return None


C = """long c_doubled(long given) { volatile long twice = given * 2; return twice; }
long c_unused(long given) { volatile long never = given; return never; }
"""
COIL = """(module mixed) (import "coil.cc" :as cc)
(extern c-doubled :as "c_doubled" :cc (cc/NativeCc::C) [i64] (-> i64))
(defn halved :inline (Never) [(whole i64)] (-> i64) (/ whole 2))
(defn main [] (-> i64) (if (= (halved (c-doubled 21)) 21) 0 1))
"""


def complaints(program, directory):
    """The kinds of things llvm-dwarfdump finds wrong with a program."""
    verified = subprocess.run([DWARFDUMP, '--verify', program], cwd=directory, capture_output=True, text=True, timeout=600)
    found = {line for line in (verified.stdout + verified.stderr).splitlines()
             if line.startswith('error') and 'ggregated error counts' not in line and ' occurred ' not in line}
    return found or ({f'exit {verified.returncode}'} if verified.returncode else set())


def linked(level, linker, directory):
    """What is wrong with a program of both languages, linked by LINKER ('' for the C compiler's), or None."""
    where = f'a program with C at {level}{linker and " by " + linker}'
    (directory / 'c.c').write_text(C)
    (directory / 'mixed.coil').write_text(COIL)
    subprocess.run(['cc', '-c', '-O0', '-gdwarf-4', '-ffunction-sections', 'c.c', '-o', 'c.o'], cwd=directory, check=True)
    flags = ['--link-flag', str(directory / 'c.o'), '--link-flag', '-Wl,--gc-sections']
    if linker:
        flags += ['--link-flag', f'-fuse-ld={linker}']
    built = subprocess.run([str(COMPILER), 'build', 'mixed.coil', '--backend', 'native', level, '-g', *flags, '-o', 'mixed'],
                           cwd=directory, capture_output=True, text=True, timeout=600)
    assert built.returncode == 0, f'{where}: {built.stdout}{built.stderr}'
    if DWARFDUMP:
        # Functions the linker dropped are each at 0, whatever compiler made them, and so over
        # one another and in no range of their unit's: what is found wrong with C alone is that.
        (directory / 'main.c').write_text('int main(void) { return 0; }')
        subprocess.run(['cc', '-O0', '-gdwarf-5', '-ffunction-sections', '-Wl,--gc-sections', 'main.c', 'c.o', '-o', 'c-alone'],
                       cwd=directory, check=True)
        wrong = complaints('mixed', directory) - complaints('c-alone', directory)
        if wrong:
            return f'{where}: not valid: ' + '; '.join(sorted(wrong)[:5])
    if shutil.which('gdb'):
        said = subprocess.run(['gdb', '-batch', '-nx', '-ex', 'break c_doubled', '-ex', 'run', '-ex', 'info args', '-ex', 'up',
                               '-ex', 'info frame', '-ex', 'break mixed.halved', '-ex', 'continue', '-ex', 'info args', 'mixed'],
                              cwd=directory, capture_output=True, text=True, timeout=600)
        for expected in ('given = 21', 'mixed.coil:4', 'whole = 42'):
            if expected not in said.stdout:
                return f'{where}: gdb does not say {expected!r}: {said.stdout[-1500:]}{said.stderr[-1500:]}'
    return None


def many_in_place(directory):
    """The most memory, in MB, that a function with many bodies in place of calls takes to compile, by the debugging
    information asked for: each body's locals are of that body alone, so they are not gone through for every other."""
    calls = '\n'.join(f'  (set! t (helper (+ t {i}) b))' + ('\n  (set! t (seen t))' if i % 5 == 0 else '') for i in range(2000))
    (directory / 'many.coil').write_text(f"""(module many)
(defn seen :inline (Never) [(x i64)] (-> i64) (- x 5))
(defn helper :inline (Always) [(x i64) (y i64)] (-> i64) (let [z (* x y)] (+ z (>> x 3))))
(defn all :inline (Never) [(a i64) (b i64)] (-> i64) (let [(mut t) a]
{calls}
  t))
(defn main [] (-> i64) (if (= (all 1 2) 0) 1 0))
""")
    peaks = {}
    for how in ('--no-debug', '-g'):
        child = subprocess.Popen([str(COMPILER), 'emit-obj', 'many.coil', '--backend', 'native', '-O2', how, '-o', 'many.o'],
                                 cwd=directory, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        said = child.stdout.read()
        _, status, used = os.wait4(child.pid, 0)
        child.returncode = os.waitstatus_to_exitcode(status)
        assert child.returncode == 0, f'many bodies in place, {how}: {said[-1500:]}'
        peaks[how] = used.ru_maxrss // (1 << 20 if sys.platform == 'darwin' else 1 << 10)
    return peaks


with tempfile.TemporaryDirectory(prefix='native-backend-debug-code-') as temporary:
    peaks = many_in_place(Path(temporary))
    assert peaks['-g'] < 1000, f'a function with 2000 bodies in place takes {peaks} MB to compile'
    print(f'a function with 2000 bodies in place: {peaks} MB')
    if sys.platform.startswith('linux') and os.uname().machine == 'x86_64':
        for level in ('-O0', '-O1', '-O2'):
            for linker in ['', *(['lld'] if shutil.which('ld.lld') else [])]:
                mistake = linked(level, linker, Path(temporary))
                assert not mistake, mistake
        print('programs of Coil and C, whose DWARF is of two versions: valid, and gdb shows both')
    jobs = [(p, level, target, Path(temporary)) for p in PROGRAMS for level in ('-O1', '-O2', '-O3') for target in TARGETS]
    with ThreadPoolExecutor(2) as pool:
        wrong = [w for w in pool.map(differs, jobs) if w]
for w in wrong:
    print(w)
assert not wrong, f'{len(wrong)} of {len(jobs)} are wrong'
print(f'native backend code with and without debugging information: {len(jobs)} the same'
      f'{", all valid DWARF" if DWARFDUMP else " (DWARF not checked: no dwarfdump)"}: PASS')
