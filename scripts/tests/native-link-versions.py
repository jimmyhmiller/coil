#!/usr/bin/env python3
"""Every backend's macOS program records the same platform, minos and sdk.

The single-object native backend links with ld directly; the
LLVM backend links through the cc driver. Both must record what the driver
records: `sdk` is the version of the SDK linked against (the system picks,
among other things, its allocator by it) and `minos` is the deployment target
the link names, else MACOSX_DEPLOYMENT_TARGET, else the SDK's version. The
objects themselves carry one build version whatever the backend. With an
SDK newer than the running system the driver records the system's version as
minos, and the direct link must too.
"""
from pathlib import Path
import json
import os
import platform
import re
import subprocess
import sys
import tempfile

if platform.system() != 'Darwin' or platform.machine() != 'arm64':
    print('native link versions: skipped (not macOS arm64)')
    raise SystemExit(0)

ROOT = Path(__file__).resolve().parents[2]
COMPILER = Path(sys.argv[1] if len(sys.argv) > 1 else os.environ['COIL']).resolve()
ENV = {k: v for k, v in os.environ.items()
       if not k.startswith('COIL_') and k != 'MACOSX_DEPLOYMENT_TARGET'}
ENV['COIL_LIBRARY_STATE'] = '0'
BACKENDS = ('llvm', 'native')

PROGRAM = '''(defn main [] (-> i64) (println "linked") 0)
'''


def version(path):
    text = subprocess.run(['otool', '-l', str(path)], capture_output=True, text=True, check=True).stdout
    found = re.search(r'cmd LC_BUILD_VERSION\n\s*cmdsize \d+\n\s*platform (\S+)\n\s*minos (\S+)\n\s*sdk (\S+)', text)
    assert found, f'{path}: no LC_BUILD_VERSION'
    return found.groups()


def link(source, out, backend, *flags, **env):
    result = subprocess.run([str(COMPILER), 'build', str(source), '--backend', backend, '--no-debug',
                             '-O1', '-o', str(out), *flags], cwd=source.parent, env=dict(ENV, **env),
                            capture_output=True, text=True, timeout=600)
    assert result.returncode == 0, result.stderr
    assert 'warning' not in result.stderr, result.stderr
    ran = subprocess.run([str(out)], capture_output=True, text=True, timeout=60)
    assert (ran.returncode, ran.stdout) == (0, 'linked\n'), ran
    return version(out)


sdk_path = subprocess.run(['xcrun', '--show-sdk-path'], capture_output=True, text=True, check=True).stdout.strip()
sdk = json.loads((Path(sdk_path) / 'SDKSettings.json').read_text())['Version']

with tempfile.TemporaryDirectory(prefix='native-link-versions-') as temporary:
    temporary = Path(temporary)
    source = temporary / 'program.coil'
    source.write_text(PROGRAM)

    objects = set()
    for backend in BACKENDS:
        obj = temporary / f'{backend}.o'
        result = subprocess.run([str(COMPILER), 'emit-obj', str(source), '--backend', backend,
                                 '--no-debug', '-O1', '-o', str(obj)], cwd=temporary, env=ENV,
                                capture_output=True, text=True, timeout=600)
        assert result.returncode == 0, result.stderr
        objects.add(version(obj))
    assert len(objects) == 1, f'objects differ in build version: {objects}'

    plain = {backend: link(source, temporary / f'plain-{backend}', backend) for backend in BACKENDS}
    assert len(set(plain.values())) == 1, f'programs differ in build version: {plain}'
    assert plain['native'][2] == sdk, f'sdk {plain["native"][2]} is not the SDK version {sdk}'

    env = {backend: link(source, temporary / f'env-{backend}', backend, MACOSX_DEPLOYMENT_TARGET='13.1')
           for backend in BACKENDS}
    assert set(env.values()) == {('1', '13.1', sdk)}, env

    # /usr/bin/ld obeys DEVELOPER_DIR. The standalone Command Line
    # Tools put SDKs directly below it, unlike the full Xcode layout.
    tools = Path('/Library/Developer/CommandLineTools')
    settings_file = tools / 'SDKs/MacOSX.sdk/SDKSettings.json'
    if settings_file.is_file():
        selected = link(source, temporary / 'command-line-tools', 'native',
                        DEVELOPER_DIR=str(tools), SDKROOT='')
        expected = json.loads(settings_file.read_text())['Version']
        assert selected[2] == expected, f'wrong SDK for {tools}: {selected[2]} vs {expected}'

    # An SDK newer than the running system: the driver falls back to the
    # system's version for minos, and so must the direct link. The copy shares
    # the real SDK's contents and only claims a later version.
    later = temporary / 'later' / 'MacOSX.sdk'
    later.mkdir(parents=True)
    for entry in Path(sdk_path).iterdir():
        if entry.name not in ('SDKSettings.json', 'SDKSettings.plist'):
            (later / entry.name).symlink_to(entry)
    settings = json.loads((Path(sdk_path) / 'SDKSettings.json').read_text())
    settings['Version'] = '99.0'
    (later / 'SDKSettings.json').write_text(json.dumps(settings))
    plist = subprocess.run(['plutil', '-convert', 'xml1', '-o', str(later / 'SDKSettings.plist'),
                            str(later / 'SDKSettings.json')], capture_output=True, text=True)
    assert plist.returncode == 0, plist.stderr
    newer = {backend: link(source, temporary / f'newer-{backend}', backend, SDKROOT=str(later))
             for backend in BACKENDS}
    assert len(set(newer.values())) == 1, f'an SDK newer than the system: {newer}'
    assert newer['native'][2] == '99.0' and newer['native'][1] != '99.0', newer

    named = {backend: link(source, temporary / f'named-{backend}', backend,
                           '--target', 'arm64-apple-macosx14.0.0', MACOSX_DEPLOYMENT_TARGET='13.1')
             for backend in BACKENDS}
    assert set(named.values()) == {('1', '14.0', sdk)}, named

print('native link versions: ok')
