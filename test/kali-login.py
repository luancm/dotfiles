"""Type the shell check at the first editable prompt of an SSH-style login."""
import os
import pty
import sys


def check_login():
    pending = b''
    sent = False

    def read_terminal(fd):
        nonlocal pending, sent
        data = os.read(fd, 4096)
        if not sent:
            pending += data
            if b'or abort compinit [n]? ' in pending:
                # "y" tells compinit to ignore the insecure directories.
                os.write(fd, b'y')
                pending = b''
            elif b'\x1b[?2004h' in pending:
                # ZLE enables bracketed paste when its line editor is ready.
                os.write(fd, b'source ~/check-shell.zsh; exit $?\n')
                sent = True
        return data

    status = pty.spawn(['zsh', '-il'], master_read=read_terminal)
    if not sent:
        sys.exit('Kali login ended before the line editor was ready')
    return os.waitstatus_to_exitcode(status)


if __name__ == '__main__':
    sys.exit(check_login())
