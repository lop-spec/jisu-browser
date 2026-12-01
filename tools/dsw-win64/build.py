#!/usr/bin/env python3
"""Generate Ninja rules from the Release/x64 command inventory of Windows CI."""
import argparse
from collections import defaultdict
import hashlib
import json
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import zipfile

HERE = Path(__file__).resolve().parent
RECIPE = json.loads((HERE / 'recipe.json').read_text())
BASE = RECIPE['baseline']
SOURCE_PATCH = HERE.parent / 'miniblink-patches/0001-script-frame-lifetime.patch'


def update(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    if not path.exists() or path.read_text() != data:
        path.write_text(data)


def patch(src):
    # Keep the pinned checkout and Ninja cache for incremental builds.
    command = ['git', '-C', str(src), 'apply']
    if subprocess.run(command + ['--reverse', '--check', str(SOURCE_PATCH)], capture_output=True).returncode:
        subprocess.run(command + [str(SOURCE_PATCH)], check=True)
    direct = src / 'ui/gfx/win/direct_write.h'
    skia = src / 'third_party/skia/src/opts/SkOpts_SetTarget.h'
    webp = src / 'third_party/libwebp/src/src/webp/config.h'
    text = direct.read_text()
    if '#include <string>\n' not in text:
        assert text.count('#include <string_view>') == 1
        update(direct, text.replace('#include <string_view>', '#include <string>\n#include <string_view>'))
    text = skia.read_text()
    if '__RTMINTRIN_H' not in text:
        assert text.count('#include <immintrin.h>') == 1
        update(skia, text.replace('#include <immintrin.h>', '''#if __clang_major__ == 19 || __clang_major__ == 20
#pragma push_macro("__RTMINTRIN_H")
#ifndef __RTMINTRIN_H
#define __RTMINTRIN_H
#endif
#endif
#include <immintrin.h>
#if __clang_major__ == 19 || __clang_major__ == 20
#pragma pop_macro("__RTMINTRIN_H")
#endif'''))
    if not webp.exists():
        update(webp, (HERE / 'webp-config.h').read_text())


def paths(src, build, check):
    projects = RECIPE['projects']
    compiles = {}
    libraries = defaultdict(list)
    for line in (HERE / 'compile.tsv').read_text().splitlines():
        project, source, output, profile = line.split('\t')
        key = f'out/tmp/{project}/win_Release_x64/{output}'
        assert key not in compiles, key
        assert project in projects
        compiles[key] = (project, source, int(profile))
    for line in (HERE / 'archive.tsv').read_text().splitlines():
        archive, obj = line.split('\t')
        libraries[archive].append(obj)
    assembly = {}
    for name in RECIPE['assembly']:
        if name.endswith('/push_registers_masm.obj'):
            source = 'v8/src/heap/base/asm/x64/push_registers_masm.asm'
        else:
            source = 'third_party/dav1d/libdav1d/src/x86/' + Path(name).stem + '.asm'
        assembly[name] = source
    assert {obj for deps in libraries.values() for obj in deps} <= (compiles.keys() | assembly.keys())
    if check:
        sources = {src / a[1] for a in compiles.values()} | {src / s for s in assembly.values()}
        missing = sorted(str(s) for s in sources if not s.is_file())
        if missing:
            raise SystemExit('Missing or differently spelled build inputs:\n' + '\n'.join(missing[:30]))
    return compiles, libraries, assembly


def vfs_overlay(src, build):
    # Windows sources and generated headers sometimes use a different case in #include.
    # The overlay only describes directories in this source tree, not the whole machine.
    def directory(path, name):
        entries = []
        for child in sorted(path.iterdir()):
            if child.name == '.git':
                continue
            if child.is_dir() and not child.is_symlink():
                entries.append(directory(child, child.name))
            elif child.is_file():
                entries.append({'type': 'file', 'name': child.name, 'external-contents': str(child)})
        return {'type': 'directory', 'name': name, 'contents': entries}
    overlay = build / 'windows-case.json'
    update(overlay, json.dumps({'version': 0, 'case-sensitive': False, 'use-external-names': False,
                                'roots': [directory(src, str(src))]}, separators=(',', ':')))
    return overlay


def generate(src, build, tools, sdk, nasm):
    patch(src)
    compiles, libraries, assembly = paths(src, build, True)
    overlay = vfs_overlay(src, build)
    bin_dir = tools / 'usr/lib/llvm-19/bin'
    p = shlex.quote
    def args(values):
        return shlex.join(str(a) for a in values).replace('$', '$$')
    libs = [sdk / 'crt/lib/x86_64', sdk / 'sdk/lib/um/x86_64', sdk / 'sdk/lib/ucrt/x86_64']
    includes = [sdk / 'crt/include', *(sdk / 'sdk/include' / d for d in ('ucrt', 'shared', 'um', 'winrt'))]
    for d in includes + libs:
        if not d.is_dir():
            raise SystemExit(f'Missing Windows SDK directory: {d}')
    # The Windows linker matches .lib names case-insensitively. Build a local name index.
    by_name = {f.name.casefold(): f for folder in reversed(libs) for f in folder.iterdir() if f.is_file()}
    def build_path(name):
        return (build if name.startswith('out/') else src) / name
    clang = bin_dir / 'clang-cl'
    lines = ['ninja_required_version = 1.10', 'rule cc',
             f'  command = cd $cwd && {p(str(clang))} $flags /showIncludes /Fo$out $in',
             '  deps = msvc', '  description = CXX $in',
             'rule masm', f'  command = {p(str(bin_dir / "llvm-ml"))} --m64 /c /Fo$out $in',
             'rule asm', f'  command = {p(str(nasm))} -f win64 $inc -o $out $in',
             'rule rc', f'  command = cd $cwd && {p(str(bin_dir / "llvm-rc"))} $flags /fo $out $in',
             'rule archive', f'  command = {p(str(bin_dir / "llvm-lib"))} /nologo /out:$out @$out.rsp',
             '  rspfile = $out.rsp', '  rspfile_content = $in', '  description = LIB $out',
             'rule link', f'  command = {p(str(bin_dir / "lld-link"))} @$out.rsp',
             '  rspfile = $out.rsp', '  rspfile_content = $flags', '  description = LINK $out']
    common = [*(f'/imsvc{d}' for d in includes), '/clang:-ivfsoverlay', f'/clang:{overlay}',
              '/clang:-Wno-invalid-offsetof', '/clang:-Wno-unused-command-line-argument']
    for obj, (project, source, profile) in compiles.items():
        dest = build_path(obj)
        dest.parent.mkdir(parents=True, exist_ok=True)
        flags = [a.replace('@src@', str(src)) for a in RECIPE['profiles'][profile] if a != '/arch:SSE2']
        lines.extend([f'build {dest}: cc {src / source} | {overlay}',
                      '  cwd = ' + args([src / RECIPE['projects'][project]]), '  flags = ' + args(flags + common)])
    for obj, source in assembly.items():
        dest = build_path(obj)
        dest.parent.mkdir(parents=True, exist_ok=True)
        lines.append(f'build {dest}: {"masm" if source.startswith("v8/") else "asm"} {src / source}')
        if not source.startswith('v8/'):
            base = src / 'third_party/dav1d'
            lines.append('  inc = ' + args(['-I' + str(base / i) + '/' for i in ('config/win/x64', 'dav1d/src', 'libdav1d/src')]))
    for library, objects in libraries.items():
        dest = build_path(library)
        dest.parent.mkdir(parents=True, exist_ok=True)
        lines.append(f'build {dest}: archive ' + ' '.join(str(build_path(o)) for o in objects))
    resource = build_path('out/tmp/maindll/win_Release_x64/maindll.res')
    res_src = src / 'build/maindll/maindll.rc'
    lines.extend([f'build {resource}: rc {res_src}', '  cwd = ' + args([res_src.parent]),
                  '  flags = ' + args(['/d', '_UNICODE', '/d', 'UNICODE', '/l', '0x0409',
                                        *(flag for d in includes for flag in ('/I', d))])])
    dll = build_path('out/win_Release_x64/mb132_x64.dll')
    deps = []
    flags = [f'/libpath:{d}' for d in libs]
    for flag in RECIPE['link']:
        if '@path@/' in flag:
            prefix, suffix = flag.split('@path@/', 1)
            path = build_path(suffix)
            if not prefix or prefix.upper() == '/DEF:':
                deps.append(str(path))
            flags.append(prefix + str(path))
        else:
            path = by_name.get(flag.casefold()) if flag.lower().endswith('.lib') else None
            flags.append(str(path) if path else flag)
    # No shell parses response-file arguments. Our owned workspace paths contain no spaces.
    lines += [f'build {dll}: link ' + ' '.join(deps), '  flags = ' + ' '.join(flags), f'default {dll}']
    update(build / 'build.ninja', '\n'.join(lines) + '\n')


def package(build, output, tools):
    source = build / 'out/win_Release_x64/mb132_x64.dll'
    exe = tools / 'usr/lib/llvm-19/bin/llvm-readobj'
    headers = subprocess.check_output([exe, '--file-headers', '--coff-exports', source], text=True)
    if not all(x in headers for x in ('IMAGE_FILE_MACHINE_AMD64', 'IMAGE_FILE_DLL', 'Name: mbInit', 'Name: mbLoadURL')):
        raise SystemExit('Wrong DLL architecture or missing MiniBlink exports')
    output.mkdir(parents=True, exist_ok=True)
    revision = subprocess.check_output(['git', '-C', str(HERE), 'rev-parse', 'HEAD'], text=True).strip()
    receipt = dict(BASE, build_commit=revision, source_patch_sha256=hashlib.sha256(SOURCE_PATCH.read_bytes()).hexdigest(),
                   build_path=str(source), file=source.name, bytes=source.stat().st_size,
                   sha256=hashlib.file_digest(source.open('rb'), 'sha256').hexdigest(),
                   builder='modelscope-dsw', scope='MiniBlink kernel, not installed Jisu browser')
    out = output / 'miniblink132-windows-x64.zip'
    tmp = out.with_suffix('.part')
    with zipfile.ZipFile(tmp, 'w', zipfile.ZIP_DEFLATED, compresslevel=3) as z:
        z.write(source, source.name)
        z.writestr('source-build.json', json.dumps(receipt, indent=2) + '\n')
    with zipfile.ZipFile(tmp) as z:
        if z.testzip():
            raise SystemExit('File integrity check failed')
    tmp.replace(out)
    update(output / 'source-build.json', json.dumps(receipt, indent=2) + '\n')
    print(out, flush=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('action', choices=['check-inventory', 'generate', 'package'])
    ap.add_argument('--source', type=Path)
    ap.add_argument('--build', type=Path)
    ap.add_argument('--tools', type=Path)
    ap.add_argument('--sdk', type=Path)
    ap.add_argument('--nasm', type=Path)
    ap.add_argument('--output', type=Path)
    a = ap.parse_args()
    if a.action == 'check-inventory':
        c, l, s = paths(None, None, False)
        print(f'{len(c)} translation units, {len(l)} libraries, {len(s)} assembly objects')
    elif a.action == 'generate':
        generate(a.source, a.build, a.tools, a.sdk, a.nasm)
    else:
        package(a.build, a.output, a.tools)


if __name__ == '__main__':
    main()
