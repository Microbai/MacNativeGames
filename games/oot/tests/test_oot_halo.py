"""The Ocarina-specific pass runs on synthetic Metal textures. No game files needed."""
from pathlib import Path
import os
import subprocess
import sys
import tempfile
import unittest

GAME = Path(__file__).resolve().parents[1]


@unittest.skipUnless(sys.platform == 'darwin', 'Metal 4 runs on macOS')
class HaloTests(unittest.TestCase):
    def test_midpoint(self):
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / 'oot-halo'
            build = subprocess.run([
                'xcrun', 'clang', '-fobjc-arc', '-std=gnu11', '-Wall', '-Wextra', '-Werror',
                '-Wno-unused-function', '-Wno-unused-parameter', '-DGAME_OOT=1', '-DGAME_NS2=1',
                '-Iruntime', '-I../../shared/runtime', '-Ithird_party/d2r_gfx/gfx/nvn/include',
                'tests/oot_halo_probe.m', '-framework', 'Metal', '-framework', 'MetalFX',
                '-framework', 'Foundation', '-framework', 'QuartzCore', '-o', str(exe)
            ], cwd=GAME, capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stderr)
            env = os.environ.copy()
            env.pop('OOT_MFX_HALO', None)
            result = subprocess.run([str(exe)], env=env, capture_output=True, text=True, timeout=60)
            if result.returncode == 77:
                self.skipTest('no Metal 4 device with read/write texture support')
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('oot halo ok', result.stdout)


if __name__ == '__main__':
    unittest.main()
