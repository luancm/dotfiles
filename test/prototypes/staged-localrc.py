"""Exercise one managed file in a disposable home. Test harness only."""
import fcntl
import os
import pwd
import secrets
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def run_worker(home, sources):
    result = subprocess.run(
        [ROOT / "lib/run-home.sh", "bash", ROOT / "test/prototypes/stage-localrc.sh", *sources],
        cwd=home,
        env={
            "HOME": str(home), "TMPDIR": str(home), "PATH": os.environ["PATH"],
            "LC_ALL": "C", "GIT_CONFIG_NOSYSTEM": "1", "GIT_TERMINAL_PROMPT": "0",
        },
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        close_fds=True,
    )
    # Only the trusted harness has the caller's output descriptor.
    output = sys.stderr if result.returncode else sys.stdout
    output.buffer.write(result.stdout)
    result.check_returncode()


def read_proposal(stage, expected):
    # The worker controls this directory. Open only a regular, unshared file
    # and bound the read to the approved size.
    fd = os.open(stage / ".localrc", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as proposal:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            raise ValueError("invalid staged .localrc")
        if proposal.read(len(expected) + 1) != expected:
            raise ValueError("staged .localrc differs from the approved template")


def check_existing(home_fd):
    info = os.stat(".localrc", dir_fd=home_fd, follow_symlinks=False)
    if not stat.S_ISREG(info.st_mode):
        raise ValueError("refusing non-regular .localrc")
    if info.st_nlink != 1:
        raise ValueError("refusing hard-linked .localrc")
    if info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise ValueError("existing .localrc needs owner review")


def apply_localrc(home_fd, expected):
    # Publish a new, private inode atomically. Never open an existing target
    # for writing, chmod it, or remove it. Concurrent creators get EEXIST.
    name = ".localrc-" + secrets.token_hex(16)
    fd = os.open(name, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600, dir_fd=home_fd)
    try:
        with os.fdopen(fd, "wb") as candidate:
            candidate.write(expected)
        try:
            os.link(name, ".localrc", src_dir_fd=home_fd, dst_dir_fd=home_fd,
                    follow_symlinks=False)
        except FileExistsError:
            check_existing(home_fd)
    finally:
        os.unlink(name, dir_fd=home_fd)


def main():
    home = Path(sys.argv[1]).resolve(strict=True)
    account_home = Path(pwd.getpwuid(os.getuid()).pw_dir).resolve()
    temp_root = Path(tempfile.gettempdir()).resolve()
    if (os.geteuid() == 0 or temp_root not in home.parents
            or home == account_home or home in account_home.parents):
        raise ValueError("requires an unprivileged user and a disposable test home")
    expected = (ROOT / ".localrc.example").read_bytes()
    home_fd = os.open(home, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        with tempfile.TemporaryDirectory(dir=home) as scratch:
            stage = Path(scratch)
            run_worker(stage, sys.argv[2:])
            read_proposal(stage, expected)
        # Serialize just publication: another publisher must not mistake the
        # brief second link to our candidate for a pre-existing hard link.
        fcntl.flock(home_fd, fcntl.LOCK_EX)
        apply_localrc(home_fd, expected)
    finally:
        os.close(home_fd)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
