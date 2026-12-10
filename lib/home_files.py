"""Publish managed files relative to the account home. Never edit a destination inode in place."""
import contextlib
import os
import re
import secrets
import stat
import subprocess
from pathlib import Path


class HomeFiles:
    def __init__(self, home):
        self.home = home
        self.fd = os.open(home, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        self.device = os.fstat(self.fd).st_dev
        self.created = []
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
    def parent(self, path, create=False):
        if any(path.is_relative_to(point) for point in self.submounts):
            raise ValueError(f'Refusing mounted storage at {path}')
        relative = path.relative_to(self.home)
        if not relative.parts or '..' in relative.parts:
            raise ValueError(f'Invalid home destination {path}')
        fd = os.dup(self.fd)
        try:
            for part in relative.parts[:-1]:
                if create:
                    try:
                        os.mkdir(part, 0o700, dir_fd=fd)
                        self.created.append((os.dup(fd), part, os.stat(part, dir_fd=fd, follow_symlinks=False)))
                    except FileExistsError:
                        pass
                child = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
                os.close(fd)
                fd = child
                self.check_fd(fd)
            yield fd, relative.name
        finally:
            os.close(fd)

    def state(self, path):
        """Return a file's type, mode and contents, without following a target link."""
        try:
            with self.parent(path) as (fd, name):
                info = os.stat(name, dir_fd=fd, follow_symlinks=False)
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

    def finish(self, rollback):
        for fd, name, original in reversed(self.created):
            try:
                if rollback and os.path.samestat(original, os.stat(name, dir_fd=fd, follow_symlinks=False)):
                    os.rmdir(name, dir_fd=fd)
            except OSError:
                pass  # An independently changed directory belongs to its creator.
            finally:
                os.close(fd)
        self.created.clear()

    def put(self, path, old, new):
        if self.state(path) != old:
            raise ValueError(f'Concurrent modification of {path}; retry setup')
        with self.parent(path, create=new is not None) as (fd, name):
            if new is None:
                os.unlink(name, dir_fd=fd)
                return
            kind, mode, value = new
            temp = '.dotfiles-' + secrets.token_hex(16)
            if kind == 'link':
                os.symlink(value, temp, dir_fd=fd)
            else:
                raw = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=fd)
                with os.fdopen(raw, 'wb') as out:
                    out.write(value)
                    os.fchmod(raw, mode & 0o777)
            try:
                if old is None:
                    os.link(temp, name, src_dir_fd=fd, dst_dir_fd=fd, follow_symlinks=False)
                else:
                    os.replace(temp, name, src_dir_fd=fd, dst_dir_fd=fd)
            finally:
                try:
                    os.unlink(temp, dir_fd=fd)
                except FileNotFoundError:
                    pass


class Changes:
    def __init__(self, files):
        self.files = files
        self.entries = {}

    def add(self, path, value):
        old = self.files.state(path)
        if old != value:
            self.entries[path] = (old, value)
        else:
            self.entries.pop(path, None)

    def report(self):
        for path, (old, new) in self.entries.items():
            verb = 'Remove' if new is None else 'Create' if old is None else 'Change'
            print(f'{verb} ~/{path.relative_to(self.files.home)}', flush=True)

    def backup(self, path, old):
        backup = path.with_name(path.name + '.backup.dotfiles')
        saved = self.files.state(backup)
        if saved is not None and saved != old:
            raise ValueError(f'Existing backup needs review: {backup}')
        self.add(backup, old)

    def apply(self):
        applied = []
        for path, (old, _) in self.entries.items():
            if self.files.state(path) != old:
                raise ValueError(f'Concurrent modification of {path}; retry setup')
        try:
            for path, (old, new) in self.entries.items():
                self.files.put(path, old, new)
                applied.append(path)
        except BaseException:
            for path in reversed(applied):
                old, new = self.entries[path]
                self.files.put(path, new, old)
            self.files.finish(True)
            raise
        self.files.finish(False)
