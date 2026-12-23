#!/usr/bin/env python3
"""From -O2 the native backend's code is the same with debugging information
(-g) as without (--no-debug), byte for byte, for both machines: over the runtime
corpus, among whose programs are some the compiler makes an entry for, of which
code is in place of a call that is in no source. And what it says of the code is
valid DWARF, where there is an llvm-dwarfdump (or dwarfdump) to tell.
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
        result = subprocess.run([str(COMPILER), 'emit-obj', str(source), '--backend', 'native', level, how,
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


with tempfile.TemporaryDirectory(prefix='native-backend-debug-code-') as temporary:
    jobs = [(p, level, target, Path(temporary)) for p in PROGRAMS for level in ('-O2', '-O3') for target in TARGETS]
    with ThreadPoolExecutor(2) as pool:
        wrong = [w for w in pool.map(differs, jobs) if w]
for w in wrong:
    print(w)
assert not wrong, f'{len(wrong)} of {len(jobs)} are wrong'
print(f'native backend code with and without debugging information: {len(jobs)} the same'
      f'{", all valid DWARF" if DWARFDUMP else " (DWARF not checked: no dwarfdump)"}: PASS')
