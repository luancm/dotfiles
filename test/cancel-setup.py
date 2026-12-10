"""Exercise terminal cancellation in a disposable, unprivileged account."""
import os
from pathlib import Path
import pty
import signal
import sys


def cancel(argv, prompts, message):
    transcript = bytearray()
    position = 0

    def respond(fd):
        nonlocal position
        data = os.read(fd, 4096)
        transcript.extend(data)
        if prompts and prompts[0][0] in transcript[position:]:
            _, answer = prompts.pop(0)
            position = len(transcript)
            os.write(fd, answer)
        return data

    signal.alarm(20)
    try:
        status = pty.spawn(argv, master_read=respond, stdin_read=lambda fd: b'')
    finally:
        signal.alarm(0)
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
identity = (b'Which identity should integrations use?', b'\n')
edit = b'Choose optional settings one by one?'
cancel(install, [identity, (edit, b'y\n'),
                 (b'global Git config?', b'\n'), (b'skills from ~/.agents?', b'\n'),
                 (b'create it if missing)?', b'\n'), (b'private dotfiles checkout?', b'y\n'),
                 (b'~/.ssh/id_ed25519 if missing?', b'\x03')], b'Home setup cancelled.')
cancel(install, [identity, (edit, b'y\n'), (b'global Git config?', b'\x04')],
       b'Home setup cancelled.')
cancel(install, [identity, (edit, b'\n'), (b'apply home changes?', b'\x04')],
       b'Home setup cancelled.')
cancel(install, [identity, (edit, b'\n'), (b'apply home changes?', b'y\n'),
                 (b'Git: What is your author', b'\x04')], b'Home setup cancelled.')
for key in (b'\x03', b'\x04'):
    cancel(['bash', 'setup-system', 'install'], [(b'Press Enter to cancel.', key)],
           b'System setup cancelled.')
assert saved_files() == before
