#!/usr/bin/env python3
"""Regressions for pinned source imports and Linux/Windows filename handling."""
import importlib.util
import json
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[1] / 'tools/dsw-win64'


def load(name):
    spec = importlib.util.spec_from_file_location(name, HERE / (name + '.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class BuildInputs(unittest.TestCase):
    def test_resource_codepage(self):
        build = load('build')
        with tempfile.TemporaryDirectory() as tmp:
            source, dest = (Path(tmp) / p for p in ('source.rc', 'output.rc'))
            text = 'VALUE "Comments", "浏览器内核"\n'
            source.write_bytes(text.encode('gb18030'))
            build.resource_utf8(source, dest)
            self.assertEqual(dest.read_text(encoding='utf-8'), text)

    def test_sdk_and_source_case_map(self):
        build = load('build')
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src, sdk, out = (root / p for p in ('src', 'sdk', 'out'))
            for p in (src, sdk, out):
                p.mkdir()
            (src / 'Example.h').write_text('source')
            (sdk / 'dxgitype.h').write_text('sdk')
            alias = sdk / 'DXGIType.h'
            if not alias.exists():
                alias.symlink_to('dxgitype.h')
            overlay = build.vfs_overlay(src, out, [sdk])
            before = overlay.read_bytes()
            (src / '_历史版本').mkdir()
            (src / '_历史版本/header.bak').write_text('not a build input')
            build.vfs_overlay(src, out, [sdk])
            self.assertEqual(before, overlay.read_bytes())
            data = json.loads(before)
            self.assertFalse(data['case-sensitive'])
            self.assertTrue(data['use-external-names'])
            self.assertEqual({r['name'] for r in data['roots']}, {str(src), str(sdk)})
            self.assertEqual(len(data['roots'][1]['contents']), 1)

    def source_fixture(self, root):
        repo = root / 'upstream'
        repo.mkdir()
        self.git(repo, 'init', '-q')
        (repo / '.git/info/attributes').write_text('* -text -crlf -filter -ident\n')
        (repo / 'mbvip/core').mkdir(parents=True)
        (repo / 'mbvip/core/mb.h').write_bytes(b'// raw CRLF\r\n')
        self.git(repo, 'add', '--', '.')
        tree = self.git(repo, 'write-tree').strip()
        sha = self.git(repo, '-c', 'user.name=Build Test', '-c', 'user.email=build-test@invalid',
                       'commit-tree', tree, '-m', 'fixture').strip()
        return repo, sha, tree

    @staticmethod
    def git(repo, *args):
        return subprocess.check_output(['git', '-C', str(repo), *args], text=True)

    def test_raw_pack_and_archive_imports(self):
        for kind in ('pack', 'archive'):
            with self.subTest(kind=kind), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                repo, sha, tree = self.source_fixture(root)
                module = load('source')
                module.BASE = {'source': sha, 'tree': tree}
                target = root / 'build'
                cache = target / 'cache/jisu-win64'
                cache.mkdir(parents=True)
                if kind == 'pack':
                    packet = subprocess.check_output(['git', '-C', str(repo), 'pack-objects', '--stdout', '--revs'],
                                                      input=(sha + '\n').encode())
                    (cache / f'miniblink132-{sha}.pack').write_bytes(packet)
                else:
                    with tarfile.open(cache / f'miniblink132-{sha}.tar.gz', 'w:gz') as archive:
                        archive.add(repo / 'mbvip', arcname='snapshot/mbvip')
                module.prepare(target)
                source = target / f'src/jisu-win64/miniblink132-{sha}'
                self.assertEqual((source / 'mbvip/core/mb.h').read_bytes(), b'// raw CRLF\r\n')
                self.assertEqual(module.git(source, 'write-tree'), tree)
                module.prepare(target)
                module.BASE['tree'] = '0' * 40
                with self.assertRaises(AssertionError):
                    module.prepare(target)


if __name__ == '__main__':
    unittest.main()
