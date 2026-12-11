"""Exercise terminal cancellation in a disposable, unprivileged account."""
import errno
import os
from pathlib import Path
import pty
import select
import signal
import sys
import time


def cancel(argv, prompts, message):
    transcript = bytearray()
    position = 0

    pid, fd = pty.fork()
    if pid == 0:
        os.execvp(argv[0], argv)

    # A closed macOS PTY need not wake pty.spawn's copy loop. Observe the
    # child separately, then drain any readable output for the assertions.
    status = None
    deadline = time.monotonic() + 20
    try:
        while time.monotonic() < deadline:
            if status is None:
                exited, result = os.waitpid(pid, os.WNOHANG)
                if exited:
                    status = result
            readable, _, _ = select.select([fd], [], [], 0 if status is not None else 0.1)
            if readable:
                try:
                    data = os.read(fd, 4096)
                except OSError as error:
                    if error.errno != errno.EIO:
                        raise
                    data = b''  # Linux signals PTY closure with EIO.
                if data:
                    transcript.extend(data)
                    sys.stdout.buffer.write(data)
                    sys.stdout.buffer.flush()
                    if prompts and prompts[0][0] in transcript[position:]:
                        _, answer = prompts.pop(0)
                        position = len(transcript)
                        os.write(fd, answer)
                    continue
            if status is not None:
                break
        else:
            waiting = prompts[0][0] if prompts else b'child exit'
            sys.exit(f'Timed out waiting for {waiting!r} in {argv}')
    finally:
        if status is None:
            os.kill(pid, signal.SIGKILL)
            os.waitpid(pid, 0)
        os.close(fd)
    if (prompts or os.waitstatus_to_exitcode(status) != 130 or message not in transcript
            or b'Traceback' in transcript or b'KeyboardInterrupt' in transcript):
        sys.exit(f'Unexpected cancellation (wait status {status})')


def saved_files():
    paths = ('.config/dotfiles/machine.conf', '.gitconfig', '.zshrc', '.localrc')
    return {name: (Path.home() / name).read_bytes() for name in paths if (Path.home() / name).exists()}


if os.environ.get('DOTFILES_TEST_DISPOSABLE') != '1':
    sys.exit('Run this test through the disposable account fixture.')
os.chdir(Path.home() / '.dotfiles')
before = saved_files()
install = ['bash', '-p', 'install']
conf_lines = before.get('.config/dotfiles/machine.conf', b'').decode(errors='ignore').splitlines()
saved_role = any(line.startswith('role=') and line.split('=', 1)[1].strip() for line in conf_lines)
saved_identity = any(
    line.startswith('profile=') and line.split('=', 1)[1].strip() in ('work', 'personal')
    for line in conf_lines
)
pre = []
if not saved_role:
    pre.append((b'Which machine profile?', b'\r'))
if not saved_identity:
    pre.append((b'Which identity should integrations use?', b'\r'))
checklist = b'Space toggle'
cancel(install, [*pre, (checklist, b'\x1b[B \x03')], b'Home setup cancelled.')
cancel(install, [*pre, (checklist, b'\x04')], b'Home setup cancelled.')
cancel(install, [*pre, (checklist, b'\r'), (b'apply home changes?', b'\x04')],
       b'Home setup cancelled.')
cancel(install, [*pre, (checklist, b'\r'), (b'apply home changes?', b'y'),
                 (b'Git: What is your author', b'\x04')], b'Home setup cancelled.')
for key in (b'\x03', b'\x04'):
    cancel(['bash', 'setup-system', 'install'], [(b'Space toggle', key)],
           b'System setup cancelled.')
assert saved_files() == before
