"""Publish managed files relative to the account home. Never edit a destination inode in place."""
import contextlib
import os
import re
import secrets
import signal
import stat
import subprocess
from pathlib import Path


NEW_DIRECTORY = ('dir', 0o700, None)


def directory_state(info):
    return ('dir', stat.S_IMODE(info.st_mode), info.st_ino)


class HomeFiles:
    def __init__(self, home):
        self.home = home
        self.fd = os.open(home, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        self.device = os.fstat(self.fd).st_dev
        self.mount = self.mount_id(self.fd)
        self.submounts = []
        if os.uname().sysname == 'Darwin':
            listing = subprocess.check_output(['/sbin/mount'], env={'LC_ALL': 'C'}, text=True)
            for record in listing.splitlines():
                device, separator, destination = record.rpartition(' on ')
                if not separator or ' (' not in destination:
                    raise ValueError('Cannot identify mounted filesystems')
                point = Path(destination.rsplit(' (', 1)[0])
                if point != home and point.is_relative_to(home):
                    self.submounts.append(point)

    def check_home_mount(self):
        """Reject a second mount exposing any of this home outside its pathname."""
        if os.uname().sysname != 'Linux':
            return

        def mount_path(field):
            # mountinfo octal-escapes whitespace and backslashes in path fields.
            raw = re.sub(rb'\\([0-7]{3})', lambda m: bytes([int(m[1], 8)]), field)
            path = Path(os.fsdecode(raw))
            if not path.is_absolute():
                raise ValueError('Cannot identify the home mount path')
            return path

        device = f'{os.major(self.device)}:{os.minor(self.device)}'.encode()
        mounts = {}
        with open('/proc/self/mountinfo', 'rb') as listing:
            for record in listing:
                mount_id, _, number, root, point, _ = record.split(b' ', 5)
                if number == device:
                    mounts[mount_id.decode()] = (mount_path(root), mount_path(point))
        if self.mount not in mounts:
            raise ValueError('Cannot identify the home mount in this namespace')
        root, point = mounts.pop(self.mount)
        home_root = root / self.home.relative_to(point)
        for root, point in mounts.values():
            if home_root.is_relative_to(root):
                alias = point / home_root.relative_to(root)
            elif root.is_relative_to(home_root):
                alias = point
            else:
                continue
            if not alias.is_relative_to(self.home):
                raise ValueError(f'Home files are also mounted at {alias}')

    @staticmethod
    def mount_id(fd):
        if os.uname().sysname == 'Linux':
            for line in Path(f'/proc/self/fdinfo/{fd}').read_text().splitlines():
                if line.startswith('mnt_id:'):
                    return line.split()[1]
            raise ValueError('Cannot identify the home mount')
        return os.fstat(fd).st_dev

    def check_fd(self, fd):
        if os.fstat(fd).st_dev != self.device or self.mount_id(fd) != self.mount:
            raise ValueError('Refusing to cross a mount inside the home')

    @contextlib.contextmanager
    def parent(self, path):
        if any(path.is_relative_to(point) for point in self.submounts):
            raise ValueError(f'Refusing mounted storage at {path}')
        relative = path.relative_to(self.home)
        if not relative.parts or '..' in relative.parts:
            raise ValueError(f'Invalid home destination {path}')
        fd = os.dup(self.fd)
        try:
            for part in relative.parts[:-1]:
                child = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
                os.close(fd)
                fd = child
                self.check_fd(fd)
            yield fd, relative.name
        finally:
            os.close(fd)

    def state(self, path, directories=False):
        """Return a file's type, mode and contents, without following a target link."""
        try:
            with self.parent(path) as (fd, name):
                info = os.stat(name, dir_fd=fd, follow_symlinks=False)
                if directories and stat.S_ISDIR(info.st_mode):
                    child = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
                    try:
                        self.check_fd(child)
                        live = os.fstat(child)
                        if not os.path.samestat(info, live):
                            raise ValueError(f'Directory changed during inspection: {path}')
                        return directory_state(live)
                    finally:
                        os.close(child)
                if info.st_nlink != 1 or info.st_uid != os.getuid():
                    raise ValueError(f'Refusing shared or unowned file {path}')
                if stat.S_ISLNK(info.st_mode):
                    return ('link', 0, os.readlink(name, dir_fd=fd))
                if not stat.S_ISREG(info.st_mode):
                    raise ValueError(f'Expected a regular file or link at {path}')
                raw = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
                with os.fdopen(raw, 'rb') as src:
                    self.check_fd(raw)
                    live = os.fstat(raw)
                    if not os.path.samestat(info, live) or live.st_nlink != 1:
                        raise ValueError(f'File changed during inspection: {path}')
                    return ('file', stat.S_IMODE(live.st_mode), src.read())
        except FileNotFoundError:
            return None

    def put(self, path, old, new):
        if self.state(path, directories=True) != old:
            raise ValueError(f'Concurrent modification of {path}; retry setup')
        with self.parent(path) as (fd, name):
            if new is None:
                if old[0] == 'dir':
                    if os.stat(name, dir_fd=fd, follow_symlinks=False).st_uid != os.getuid():
                        raise ValueError(f'Refusing to remove unowned directory {path}')
                    os.rmdir(name, dir_fd=fd)
                else:
                    os.unlink(name, dir_fd=fd)
                return
            kind, mode, value = new
            if kind == 'dir':
                # The single-threaded publisher also uses this path to restore
                # the original directory mode during rollback.
                mask = os.umask(0)
                try:
                    os.mkdir(name, mode, dir_fd=fd)
                finally:
                    os.umask(mask)
                return directory_state(os.stat(name, dir_fd=fd, follow_symlinks=False))
            temp = '.dotfiles-' + secrets.token_hex(16)
            if kind == 'link':
                os.symlink(value, temp, dir_fd=fd)
            else:
                raw = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=fd)
            try:
                if kind != 'link':
                    with os.fdopen(raw, 'wb') as out:
                        out.write(value)
                        os.fchmod(raw, mode & 0o777)
                if old is None:
                    os.link(temp, name, src_dir_fd=fd, dst_dir_fd=fd, follow_symlinks=False)
                else:
                    os.replace(temp, name, src_dir_fd=fd, dst_dir_fd=fd)
            finally:
                try:
                    os.unlink(temp, dir_fd=fd)
                except FileNotFoundError:
                    pass
        return new


@contextlib.contextmanager
def defer_interrupt():
    previous = signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGINT})
    try:
        yield
    finally:
        signal.pthread_sigmask(signal.SIG_SETMASK, previous)


class Changes:
    def __init__(self, files):
        self.files = files
        self.entries = {}
        self.unchanged = {}  # Path -> kind observed while planning.

    def before(self, path, directories=False):
        # A child behind a file or symlink scheduled to become a directory
        # does not exist in the original tree. Never traverse the old leaf.
        for parent in path.parents:
            change = self.entries.get(parent)
            if change and change[0] and change[0][0] != 'dir' and change[1] == NEW_DIRECTORY:
                return None
        return self.files.state(path, directories=directories)

    def after(self, path, directories=False):
        if path in self.entries:
            return self.entries[path][1]
        return self.before(path, directories=directories)

    def note_unchanged(self, path, kind):
        if path not in self.entries:
            self.unchanged[path] = kind

    def add(self, path, value, directories=False):
        old = self.before(path, directories=directories)
        if old != value:
            self.entries[path] = (old, value)
            self.unchanged.pop(path, None)
        else:
            self.entries.pop(path, None)
            self.note_unchanged(path, value[0] if value else None)

    def report(self, ui=None, *, verbose=False):
        if ui is None:
            from ui import create_ui
            ui = create_ui('plain')
        ui.changes(
            self.entries,
            self.files.home,
            unchanged_count=len(self.unchanged),
            unchanged_paths=self.unchanged,
            verbose=verbose,
        )

    def backup(self, path, old):
        backup = path.with_name(path.name + '.backup.dotfiles')
        saved = self.files.state(backup)
        if saved is not None and saved != old:
            raise ValueError(f'Existing backup needs review: {backup}')
        self.add(backup, old)

    def apply(self):
        # Make implicit parents explicit so the same journal can undo mkdir,
        # rmdir and file changes in reverse dependency order.
        home = self.files.home
        parents = {p for path, (_, new) in self.entries.items() if new for p in path.parents
                   if p != home and p.is_relative_to(home)}
        for path in sorted(parents, key=lambda p: len(p.parts)):
            if path not in self.entries and self.before(path, directories=True) is None:
                self.entries[path] = None, NEW_DIRECTORY

        removals, directories, writes = [], [], []
        for path, (old, new) in self.entries.items():
            if self.before(path, directories=True) != old:
                raise ValueError(f'Concurrent modification of {path}; retry setup')
            if old and (new is None or 'dir' in (old[0], new[0])):
                if old[0] == 'dir':
                    with self.files.parent(path / 'entry') as (fd, _):
                        for name in os.listdir(fd):
                            if path / name not in self.entries:
                                raise ValueError(f'Directory contains a local entry: {path / name}')
                removals.append((path, old, None))
                old = None
            if new:
                target = directories if new[0] == 'dir' else writes
                target.append((path, old, new))
        removals.sort(key=lambda op: len(op[0].parts), reverse=True)
        directories.sort(key=lambda op: len(op[0].parts))
        applied = []
        try:
            for path, old, new in removals + directories + writes:
                # Record the write before delivering a pending Ctrl+C.
                with defer_interrupt():
                    installed = self.files.put(path, old, new)
                    applied.append((path, old, installed))
        except BaseException:
            with defer_interrupt():
                for path, old, new in reversed(applied):
                    self.files.put(path, new, old)
            raise
