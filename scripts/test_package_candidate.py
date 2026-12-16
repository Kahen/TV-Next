import hashlib
import os
import json
from pathlib import Path
import tarfile
import tempfile
import unittest
from package_candidate import archive_directory, package, platform_suffix, version_name
from unittest.mock import patch


class CandidatePackagingTests(unittest.TestCase):
    def test_archive_is_independent_of_file_mtime_and_has_safe_owned_paths(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / 'web'
            (source / 'assets').mkdir(parents=True)
            (source / 'index.html').write_text('owned')
            (source / 'assets/app.js').write_text('owned script')
            first, second = root / 'first.tar.gz', root / 'second.tar.gz'
            archive_directory(source, first, 'web', 123456)
            os.utime(source / 'index.html', (999999, 999999))
            archive_directory(source, second, 'web', 123456)
            self.assertEqual(hashlib.sha256(first.read_bytes()).digest(), hashlib.sha256(second.read_bytes()).digest())
            with tarfile.open(first) as archive:
                self.assertEqual(archive.getnames(), ['web/assets/app.js', 'web/index.html'])
                self.assertTrue(all(item.uid == 0 and item.mtime == 123456 for item in archive))
            (source / 'escape').symlink_to(root)
            with self.assertRaises(ValueError):
                archive_directory(source, root / 'bad.tar.gz', 'web', 123456)

    def test_architecture_is_validated_and_bound_to_archive_and_manifest(self):
        for value in ('linux/arm/v7', 'linux/ARM64', 'linux/../arm64', 'windows/amd64'):
            with self.assertRaises(ValueError, msg=value):
                platform_suffix(value)
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            for relative in ('services/api/gradle', 'apps/web/dist'):
                (root / relative).mkdir(parents=True)
            for name in ('LICENSE.md', 'NOTICE.md', 'build-inputs.lock.json',
                         'services/api/gradle.lockfile', 'services/api/gradle/verification-metadata.xml',
                         'apps/web/npm-audit.json', 'apps/web/sbom-web.cdx.json',
                         'apps/web/dist/index.html', 'api.jar', 'images.tar.gz'):
                (root / name).write_text('fixture')
            ids = root / 'ids.json'
            ids.write_text(json.dumps({'api': 'sha256:' + 'a' * 64, 'web': 'sha256:' + 'b' * 64}))
            for arch in ('amd64', 'arm64'):
                with patch('package_candidate.subprocess.check_output', side_effect=['deadbeef', '1', b'owned source']), \
                     patch('package_candidate.build_sbom'), patch('package_candidate.render', return_value='{}'):
                    output = root / arch
                    package(root, output, 'v1.2.3', root / 'apps/web/dist', root / 'api.jar',
                            root / 'images.tar.gz', ids, 'linux/' + arch)
                    archive = f'tv-next-v1.2.3-linux-{arch}-images.tar.gz'
                    manifest = json.loads((output / 'manifest.json').read_text())
                    self.assertEqual(manifest['container_platform'], 'linux/' + arch)
                    self.assertEqual((output / archive).read_text(), 'fixture')
                    self.assertIn(archive, manifest['files'])
                    self.assertIn(archive, (output / 'SHA256SUMS').read_text())

    def test_version_cannot_inject_paths_shell_options_or_ambiguous_names(self):
        for value in ['v1.2.3', 'v0.2.0-rc.1']:
            self.assertEqual(version_name(value), value)
        for value in ['../escape', '--help', 'v1.2.3\n', 'v01.2.3', 'v1.2.3-rc.0', 'v1.2.3;id', 'latest']:
            with self.assertRaises(ValueError, msg=value):
                version_name(value)


if __name__ == '__main__':
    unittest.main()
