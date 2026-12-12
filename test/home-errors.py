"""Regression checks for home setup and its Linux sandbox prerequisites."""
from contextlib import ExitStack
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'lib'))
from home_setup import Changes, HomeFiles, fast_forward
import home_worker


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


class SandboxDependencies(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.platform = stack.enter_context(patch('home_worker.platform.system', return_value='Linux'))
        self.probe = stack.enter_context(patch('home_worker.missing_sandbox_deps', return_value=['bubblewrap']))
        self.tty = stack.enter_context(patch('sys.stdout.isatty', return_value=True))
        stack.enter_context(patch('home_worker.os.access', return_value=True))
        self.marker = '/etc/debian_version'
        stack.enter_context(patch.object(Path, 'is_file', lambda path: str(path) == self.marker))
        self.prompt = stack.enter_context(patch('builtins.input', return_value=''))
        self.run = stack.enter_context(patch('home_worker.subprocess.run'))

    def test_package_commands(self):
        for marker, missing, expected in (
            ('/etc/debian_version', ['bubblewrap'], ['/usr/bin/apt-get', 'install', 'bubblewrap']),
            ('/etc/debian_version', ['libseccomp'], ['/usr/bin/apt-get', 'install', 'libseccomp2']),
            ('/etc/debian_version', ['bubblewrap', 'libseccomp'],
             ['/usr/bin/apt-get', 'install', 'bubblewrap', 'libseccomp2']),
            ('/etc/arch-release', ['bubblewrap', 'libseccomp'],
             ['/usr/bin/pacman', '-S', '--needed', 'bubblewrap', 'libseccomp']),
            ('', ['bubblewrap'], []),
        ):
            self.marker = marker
            with self.subTest(marker=marker, missing=missing):
                self.assertEqual(home_worker.sandbox_install_command(missing), expected)

    def test_approval_installs_only_missing_packages_and_rechecks(self):
        self.probe.side_effect = [['libseccomp'], []]
        self.prompt.return_value = 'y'
        home_worker.ensure_linux_sandbox(True)
        self.prompt.assert_called_once()
        self.run.assert_called_once_with(
            ['/usr/bin/sudo', '/usr/bin/apt-get', 'install', 'libseccomp2'], cwd='/', check=True
        )
        self.assertEqual(self.probe.call_count, 2)

    def test_remaining_dependency_stops_after_install(self):
        self.prompt.return_value = 'yes'
        with self.assertRaisesRegex(ValueError, 'bubblewrap'):
            home_worker.ensure_linux_sandbox(True)
        self.run.assert_called_once()

    def test_package_manager_failure_stops_install(self):
        self.prompt.return_value = 'yes'
        self.run.side_effect = subprocess.CalledProcessError(1, 'sudo')
        with self.assertRaises(subprocess.CalledProcessError):
            home_worker.ensure_linux_sandbox(True)
        self.probe.assert_called_once()

    def test_declining_or_running_unattended_never_installs(self):
        for interactive, tty in ((True, True), (False, True), (True, False)):
            self.prompt.reset_mock()
            self.tty.return_value = tty
            with self.subTest(interactive=interactive, tty=tty):
                message = 'Skipped' if interactive and tty else 'sudo apt-get install bubblewrap'
                with self.assertRaisesRegex(ValueError, message):
                    home_worker.ensure_linux_sandbox(interactive)
                self.assertEqual(self.prompt.called, interactive and tty)
                self.run.assert_not_called()

    def test_ready_or_non_linux_skips_install(self):
        self.probe.return_value = []
        home_worker.ensure_linux_sandbox(True)
        self.probe.assert_called_once()
        self.platform.return_value = 'Darwin'
        home_worker.ensure_linux_sandbox(True)
        self.probe.assert_called_once()
        self.prompt.assert_not_called()
        self.run.assert_not_called()


if __name__ == '__main__':
    unittest.main()
