#!/usr/bin/env python3
"""What a debugger shows of tests/backend/debug-values.coil and four programs of other kinds beside it,
debug-floats, debug-machine, debug-table and debug-calls, from -O1 is what it
shows of what LLVM makes without optimization, or that it is nowhere: at each call of `stop`, for
every function under way, its name, the line it is at, and each of its
variables. The calls are the same ones in the same order, so a value that was
right a moment ago is found out too. And a breakpoint on a function that is in
place of its calls, a step over a call, and `finish` do what they do there.
    native-backend-debug-values.py COMPILER [FILE.coil ...]
Another FILE is one with a function `stop` too, and no more is asked of it than
what its variables are. The debugger is lldb on a Mac and gdb elsewhere; it imports this file as well,
with DEBUG_VALUES_OF the program and DEBUG_VALUES_TO where to write what it shows."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve() if '__file__' in globals() else None
SOURCE = os.environ.get('DEBUG_VALUES_IN', 'debug-values.coil')
MODULE = Path(SOURCE).stem
# What is in place of its calls, and how many lines are stepped over in it.
INLINED, GIVEN, STEPS = 'debug-values.weighed', ('value', 'weight'), 3
# What is looked at as it is entered, and what it is given.
FIRST, ENTERED_WITH = 'debug-values.held', {'whole': 4321, 'real': 2.5}


def plain(name):
    """A function's name as it is written in the source."""
    name = (name or '').split('(')[0]
    return name if name.startswith(MODULE + '.') or name == 'main' else f'{MODULE}.{name}'


# The functions whose frames tail calls gave up, and a debugger worked out, since last looked.
TAILS = []


def tail_called(out, name, path, line):
    """Whether a debugger is right to say that NAME, whose frame a tail call gave up, is what
    called the last of the frames OUT: the call is on the line it says. LLVM's program, which is
    compared with, does not tell of these, and there is nothing left of their variables."""
    inner = out[-1][0].split('.')[-1]
    text = Path(path).read_text().splitlines()[line - 1]
    assert f'({inner} ' in text, f'{name}:{line} is shown to have called {inner} last, and has {text.strip()}'
    TAILS.append(name)


def by_lldb(debugger, lldb):
    debugger.SetAsync(False)
    target = debugger.CreateTarget(os.environ['DEBUG_VALUES_OF'])
    options = lldb.SBLaunchInfo([])

    def frames(thread):
        # From the program's innermost: what is stopped in may be the library's, in its place.
        out = []
        for frame in thread:
            at = frame.GetLineEntry()
            if at.GetFileSpec().GetFilename() != SOURCE:
                if out:
                    break
                continue
            if frame.IsArtificial():
                tail_called(out, plain(frame.GetFunctionName()), at.GetFileSpec().fullpath, at.GetLine())
                continue
            shown = {}
            for v in frame.GetVariables(True, True, False, True):
                if v.GetNumChildren() and not v.GetType().IsPointerType():
                    continue
                error = lldb.SBError()
                # lldb calls an f64 a double.
                real = v.GetType().GetBasicType() == lldb.eBasicTypeDouble
                value = v.GetData().GetDouble(error, 0) if real else v.GetValueAsSigned(error)
                if v.GetType().IsPointerType():
                    # Where things are is another place in each program.
                    value = 'an address' if value else 0
                shown[v.GetName()] = [v.GetDeclaration().GetLine(), None if v.GetError().Fail() or error.Fail() else value]
            entry = frame.GetSymbol().GetStartAddress().GetLoadAddress(target)
            out.append([plain(frame.GetFunctionName()), at.GetLine(), shown, frame.GetPC() == entry])
        return out

    def run(name, each):
        point = target.BreakpointCreateByName(name)
        assert point.GetNumLocations(), f'no breakpoint on {name}'
        process = target.LaunchSimple(None, None, os.getcwd())
        while process.GetState() == lldb.eStateStopped:
            each(process.GetThreadAtIndex(0))
            process.Continue()
        assert process.GetExitStatus() == 0, 'the program did not end well'
        target.BreakpointDelete(point.GetID())

    def step(thread):
        thread.StepOver()
    def finish(thread):
        thread.StepOut()
    return run, frames, step, finish


def by_gdb(gdb):
    gdb.execute('set pagination off')
    gdb.execute('set confirm off')
    gdb.execute('file ' + os.environ['DEBUG_VALUES_OF'])

    def frames(_):
        out, frame = [], gdb.newest_frame()
        while frame:
            at = frame.find_sal()
            if not at.symtab or os.path.basename(at.symtab.filename) != SOURCE:
                if out:
                    break
                frame = frame.older()
                continue
            if frame.type() == gdb.TAILCALL_FRAME:
                tail_called(out, plain(frame.name()), at.symtab.fullname(), at.line)
                frame = frame.older()
                continue
            shown, block = {}, frame.block()
            while block:
                for symbol in block:
                    if (symbol.is_variable or symbol.is_argument) and symbol.name not in shown:
                        value = symbol.value(frame)
                        if value.type.strip_typedefs().code in (gdb.TYPE_CODE_STRUCT, gdb.TYPE_CODE_ARRAY):
                            continue
                        there = None
                        if not value.is_optimized_out:
                            there = float(value) if str(value.type) == 'f64' else int(value)
                            if value.type.strip_typedefs().code == gdb.TYPE_CODE_PTR and there:
                                there = 'an address'
                        shown[symbol.name] = [symbol.line, there]
                if block.function:
                    break
                block = block.superblock
            entry = frame.function() and frame.function().value().address
            out.append([plain(frame.name()), at.line, shown, frame.pc() == int(entry or 0)])
            frame = frame.older()
        return out

    def run(name, each):
        point = gdb.Breakpoint(name)
        assert not point.pending, f'no breakpoint on {name}'
        gdb.execute('run > /dev/null', to_string=True)
        while gdb.selected_inferior().pid:
            each(None)
            gdb.execute('continue', to_string=True)
        assert int(gdb.parse_and_eval('$_exitcode')) == 0, 'the program did not end well'
        point.delete()

    def step(_):
        gdb.execute('next', to_string=True)
    def finish(_):
        gdb.execute('finish', to_string=True)
    return run, frames, step, finish


def look(run, frames, step, finish):
    """Written to DEBUG_VALUES_TO: the frames at every stop, and what steps from an inlined function do."""
    stops, entered, tails = [], [], []

    def stopped(thread):
        TAILS.clear()
        stops.append(frames(thread))
        tails.append(list(TAILS))
    run(f'{MODULE}.stop', stopped)

    def walk(thread):
        # Where it stops for the function; the functions that steps go through; and where `finish` goes.
        at = frames(thread)
        passed = []
        for _ in range(STEPS):
            step(thread)
            passed.append([f[0] for f in frames(thread)])
            if passed[-1] != [f[0] for f in at]:
                break
        entered.append({'at': at, 'passed': passed})
    left, first = [], []
    if FIRST.startswith(MODULE + '.') and sys.platform != 'darwin':
        # At the function's first byte, not where a debugger would stop for it.
        run(f"*'{FIRST}'", lambda thread: first.append(frames(thread)[0]))

    def leave(thread):
        from_ = [f[0] for f in frames(thread)]
        finish(thread)
        left.append([from_, [f[0] for f in frames(thread)]])
    if INLINED.startswith(MODULE + '.'):
        run(INLINED, walk)
        run(INLINED, leave)
    Path(os.environ['DEBUG_VALUES_TO']).write_text(json.dumps({'stops': stops, 'entered': entered, 'left': left, 'first': first, 'tails': tails}))


def __lldb_init_module(debugger, _names):
    import lldb
    look(*by_lldb(debugger, lldb))


def shown(compiler, debugger, directory, source, level, backend='native'):
    program, out = directory / f'program{level}', directory / f'shown{level}.json'
    out.unlink(missing_ok=True)
    built = subprocess.run([str(compiler), 'build', str(source), '--backend', backend,
                            level, '-g', '--no-safety', '-o', str(program)], cwd=HERE.parents[2], capture_output=True, text=True, timeout=600)
    assert built.returncode == 0, built.stdout + built.stderr
    # lldb could read the object itself; what is looked at is what dsymutil makes of it.
    assert sys.platform != 'darwin' or Path(f'{program}.dSYM').is_dir(), f'{level}: no dSYM: {built.stdout}{built.stderr}'
    script = directory / 'debug_values.py'
    shutil.copy(HERE, script)
    if 'lldb' in Path(debugger).name:
        command = [debugger, '-b', '-o', f'command script import {script}']
    else:
        command = [debugger, '-batch', '-nx', '-iex', 'set auto-load python-scripts off', '-x', str(script)]
    said = subprocess.run(command, env=dict(os.environ, DEBUG_VALUES_IN=source.name, DEBUG_VALUES_OF=str(program), DEBUG_VALUES_TO=str(out)),
                          capture_output=True, text=True, timeout=600)
    assert out.exists(), f'{level}: {said.stdout[-3000:]}{said.stderr[-3000:]}'
    return json.loads(out.read_text())


def compare(compiler, debugger, directory, source):
    """What is wrong with what is shown of SOURCE, and how many values are right, for each level."""
    own = source.name == 'debug-values.coil'
    true = shown(compiler, debugger, directory, source, '-O0', 'llvm')
    # A variable is there from the line after the one that makes it: while that one is under
    # way it has no value, whatever is where it will be.
    zero = {(f[0], name) for stop in true['stops'] for f in stop for name, (made, v) in f[2].items() if made < f[1] and not v}
    assert not (own and zero), f'the program has variables that are 0, or nowhere, without optimization: {zero}'
    results = []
    for level in ('-O1', '-O2', '-O3'):
        found = shown(compiler, debugger, directory, source, level, os.environ.get('DEBUG_VALUES_BACKEND', 'native'))
        wrong, right, nowhere = [], 0, []
        if len(found['stops']) != len(true['stops']):
            wrong.append(f"{len(found['stops'])} stops, not {len(true['stops'])}")
        for k, (ours, theirs) in enumerate(zip(found['stops'], true['stops'])):
            # gdb stops for a function at its first byte, on the line it is defined at, when what
            # its prologue is followed by is another file's, put in place there. It has been given
            # what it is given all the same.
            if ours and ours[0][0] == f'{source.stem}.stop' and ours[0][1] == ours[0][2]['v'][0]:
                assert ours[0][2]['v'][1] is not None, f'stop {k}: what stop is given is nowhere'
                ours[0][1] = theirs[0][1]
            # A frame that a tail call gave up here and not there: the debugger says whose it was.
            if len(ours) < len(theirs):
                theirs = [f for f in theirs if f[0] not in found['tails'][k]]
            if [f[:2] for f in ours] != [f[:2] for f in theirs]:
                wrong.append(f'stop {k}: in {[f[:2] for f in ours]}, not {[f[:2] for f in theirs]}')
                continue
            for (name, line, values, _), (_, _, real, _) in zip(ours, theirs):
                # What it is given is listed in its order, also where some of it is nowhere by now.
                listed = [variable for variable in values if variable in GIVEN]
                if name == INLINED and listed != list(GIVEN):
                    wrong.append(f'stop {k}: {name}:{line} is shown to be given {listed}, not {list(GIVEN)}')
                for variable in values.keys() - real.keys():
                    if values[variable][1] is not None:
                        wrong.append(f'stop {k}: {name}:{line} {variable} is {values[variable][1]}, and there is none')
                for variable, (made, value) in real.items():
                    _, is_ = values.get(variable, (made, None))
                    if made >= line:
                        if is_ is not None:
                            wrong.append(f'stop {k}: {name}:{line} {variable} is {is_}, before it is made')
                    elif is_ is None:
                        nowhere.append(f'{name}:{line} {variable}')
                    elif is_ != value:
                        wrong.append(f'stop {k}: {name}:{line} {variable} is {is_}, not {value}')
                    else:
                        right += 1
        # `either` went on through a pointer to the first two, which nothing can tell of.
        if source.name == 'debug-calls.coil' and any(found['tails'][:2]):
            wrong.append(f"frames are made up of calls that were not made: {found['tails']}")
        # A debugger stops where the first of an inlined call's code is, which a way through it may
        # miss: so not each time, but always in what is one of the calls, and with what that is given.
        calls = [([f[0] for f in e['at']], [e['at'][0][2][name][1] for name in GIVEN]) for e in true['entered'] if e['at']]
        if calls and not found['entered']:
            wrong.append(f'{INLINED}: no stop for it')
        for k, ours in enumerate(found['entered']):
            names = [f[0] for f in ours['at']]
            given = [ours['at'][0][2].get(name, (0, None))[1] for name in GIVEN] if names else []
            if not any(names == at and all(a in (None, b) for a, b in zip(given, real)) for at, real in calls):
                wrong.append(f'{INLINED} {k}: in {names} with {given}, which is none of its calls')
            # A step over a call is not into it.
            if any(f'{MODULE}.stop' in names for names in ours['passed']):
                wrong.append(f"{INLINED} {k}: steps went into a call: {ours['passed']}")
        for k, (before, after) in enumerate(found['left']):
            if after != before[1:]:
                wrong.append(f'{INLINED} {k}: finish went from {before} to {after}')
        if own and sys.platform != 'darwin':
            given = [{name: value for name, (_, value) in f[2].items()} for f in found['first'] if f[3]]
            if given != [ENTERED_WITH]:
                wrong.append(f"{FIRST}: entered with {found['first']}, not {ENTERED_WITH}")
        results.append((level, len(true['stops']), wrong, right, nowhere))
    return results


def main():
    compiler = Path(sys.argv[1] if len(sys.argv) > 1 else os.environ['COIL']).resolve()
    debugger = shutil.which('lldb' if sys.platform == 'darwin' else 'gdb')
    assert debugger, 'no debugger'
    own = HERE.parents[2] / 'tests/backend' / 'debug-values.coil'
    bad = 0
    with tempfile.TemporaryDirectory(prefix='native-backend-debug-values-') as temporary:
        for source in [Path(f).resolve() for f in sys.argv[2:]] or [own, *(own.with_name(f'debug-{kind}.coil') for kind in ('floats', 'machine', 'table', 'calls'))]:
            for level, stops, wrong, right, nowhere in compare(compiler, debugger, Path(temporary), source):
                told = 100 * right // max(1, right + len(nowhere))
                print(f'{source.name} {level}: at {stops} stops {right} values are right, {len(wrong)} wrong and '
                      f'{len(nowhere)} nowhere ({told}% are somewhere)', *wrong[:20], sep='\n  ', flush=True)
                bad += len(wrong)
                if source == own:
                    assert stops >= 24, f'only {stops} stops'
                    assert told >= 35, f'{level}: only {told}% of the variables are somewhere: {sorted(set(nowhere))}'
    assert not bad, f'{bad} wrong'
    print('what a debugger shows of optimized code: PASS')


if os.environ.get('DEBUG_VALUES_OF') and 'gdb' in sys.modules:
    look(*by_gdb(sys.modules['gdb']))
elif __name__ == '__main__':
    main()
