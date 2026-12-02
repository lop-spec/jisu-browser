#!/usr/bin/env python3
"""Import the pinned upstream Git tree, with an offline pack for restricted networks."""
import argparse
import json
from pathlib import Path
import subprocess
import tarfile

BASE = json.loads((Path(__file__).with_name('recipe.json')).read_text())['baseline']


def git(src, *args):
    return subprocess.check_output(['git', '-C', str(src), '-c', 'core.autocrlf=false',
                                    '-c', 'core.filemode=true', *args], text=True).strip()


def import_archive(archive, incoming):
    with tarfile.open(archive, 'r:gz') as file:
        members = file.getmembers()
        prefix = members[0].name.split('/', 1)[0] + '/'
        for member in members:
            if member.name + '/' == prefix:
                continue
            assert member.name.startswith(prefix)
            member.name = member.name[len(prefix):]
            assert member.name.split('/')[0] != '.git'
            file.extract(member, incoming, filter='data')
    # Reconstruct the exact bytes and executable bits, not normalized text.
    (incoming / '.git/info/attributes').write_text('* -text -crlf -filter -ident -working-tree-encoding\n')
    git(incoming, 'add', '-f', '--', '.')


def prepare(root):
    sha, tree = BASE['source'], BASE['tree']
    work = root / 'cache/jisu-win64'
    src = root / f'src/jisu-win64/miniblink132-{sha}'
    marker = work / f'source-{sha}.complete'
    if marker.is_file() and (src / 'mbvip/core/mb.h').is_file():
        assert git(src, 'write-tree') == tree, 'Cached source index does not match the pinned tree'
        return
    incoming = work / f'source-{sha}.incomplete'
    incoming.mkdir(parents=True, exist_ok=True)
    git(incoming, 'init', '-q')
    pack = work / f'miniblink132-{sha}.pack'
    archive = work / f'miniblink132-{sha}.tar.gz'
    if pack.is_file():
        # Transfer Git objects rather than a Windows export with transformed line endings.
        (incoming / '.git/shallow').write_text(sha + '\n')
        with pack.open('rb') as file:
            subprocess.run(['git', '-C', str(incoming), 'index-pack', '--stdin'], stdin=file, check=True)
        assert git(incoming, 'rev-parse', f'{sha}^{{tree}}') == tree
        git(incoming, 'checkout', '--detach', sha)
    elif archive.is_file():
        import_archive(archive, incoming)
    else:
        try:
            subprocess.run(['git', '-C', str(incoming), '-c', 'credential.helper=',
                            '-c', 'http.version=HTTP/1.1', 'fetch', '--no-tags', '--depth=1',
                            'https://github.com/weolar/miniblink132.git', sha], check=True, timeout=900)
            git(incoming, 'checkout', '--detach', sha)
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            part = archive.with_suffix('.part')
            subprocess.run(['curl', '-fSL', '--http1.1', '--connect-timeout', '10',
                            '--max-time', '3600', '-o', str(part),
                            f'https://codeload.github.com/weolar/miniblink132/tar.gz/{sha}'], check=True)
            with tarfile.open(part, 'r:gz') as file:
                file.getmembers()
            part.replace(archive)
            import_archive(archive, incoming)
    assert git(incoming, 'write-tree') == tree, 'Imported source tree does not match the pinned upstream tree'
    assert (incoming / 'mbvip/core/mb.h').is_file()
    assert not src.exists(), f'Unverified source already at {src}; preserved for inspection'
    src.parent.mkdir(parents=True, exist_ok=True)
    incoming.rename(src)
    marker.touch()
    print(f'Verified source tree {tree}', flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('root', type=Path)
    prepare(parser.parse_args().root)
