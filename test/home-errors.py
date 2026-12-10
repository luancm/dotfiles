"""Regression checks for interrupted home writes and concurrent checkout edits."""
import os
from pathlib import Path
import signal
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'lib'))
from home_setup import Changes, HomeFiles, fast_forward


class HomeErrors(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.files = HomeFiles(self.home)
        self.addCleanup(os.close, self.files.fd)
        self.changes = Changes(self.files)

    def test_interrupt_after_write_and_during_rollback(self):
        paths = [self.home / name for name in ('one', 'two')]
        for path in paths:
            path.write_bytes(b'old')
            self.changes.add(path, ('file', 0o600, b'new'))
        put = self.files.put

        def interrupt(path, before, after):
            installed = put(path, before, after)
            if path == paths[1]:  # Interrupt after both the write and its undo.
                os.kill(os.getpid(), signal.SIGINT)
            return installed

        with patch.object(self.files, 'put', interrupt), self.assertRaises(KeyboardInterrupt):
            self.changes.apply()
        self.assertEqual([path.read_bytes() for path in paths], [b'old', b'old'])

    def test_file_removed_while_staging(self):
        checkout = self.home / 'repo'
        (checkout / '.git').mkdir(parents=True)
        path = checkout / 'removed'
        path.touch()
        stage = self.home / 'stage'
        stage.mkdir()
        state = self.files.state

        def remove_then_read(candidate, directories):
            if candidate == path:
                candidate.unlink()
            return state(candidate, directories)

        with patch.object(self.files, 'state', remove_then_read):
            with self.assertRaisesRegex(ValueError, 'Checkout changed while reading removed'):
                fast_forward(checkout, self.changes, stage, {})


if __name__ == '__main__':
    unittest.main()
