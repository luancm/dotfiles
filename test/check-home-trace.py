"""Check an unfiltered strace -ff -yy recording of a disposable Linux home run."""
import ast
import os
from pathlib import Path
import re
import sys

HOME = '/home/dev'
# Calls exercised by the fixture which do not change named files.
READ_ONLY = set("""
fadvise64 flistxattr fgetxattr access alarm arch_prctl brk capget close close_range dup dup2 dup3 epoll_create1
eventfd2 faccessat faccessat2 flock fstat fstatfs futex getcwd getdents64
getegid geteuid getgid getgroups getpgrp getpid getppid getrandom gettid getuid
lseek lstat madvise memfd_create munmap newfstatat pipe pipe2 poll ppoll pread64
prlimit64 read readlink readlinkat readv recvfrom rseq rt_sigaction rt_sigprocmask
rt_sigreturn sched_getaffinity set_robust_list set_tid_address setitimer
sigaltstack signalfd4 stat statfs statx sysinfo umask uname wait4 waitid
exit exit_group setfsuid setfsgid clock_gettime nanosleep clock_nanosleep getrlimit times getrusage
""".split())
# Argument positions. For *at calls the preceding argument is a directory fd.
PATH_ARGS = {'mkdir': (0,), 'chmod': (0,), 'unlink': (0,), 'rmdir': (0,),
             'creat': (0,), 'symlink': (1,), 'rename': (0, 1), 'link': (0, 1),
             'mkdirat': (1,), 'unlinkat': (1,), 'symlinkat': (2,),
             'linkat': (1, 3), 'renameat': (1, 3), 'fchmodat': (1,)}
CALL = re.compile(r'^([a-z0-9_]+)\((.*)\)\s+= (.*)$')
STRING = r'"(?:\\.|[^"\\])*"'
FIELD = re.compile(r'(?:' + STRING + r'|[^,"])+')
FD = re.compile(r'(?:\d+|AT_FDCWD)<(.+)>(?:\(deleted\))?$')


def descriptor(value):
    match = FD.fullmatch(value)
    if not match:
        raise ValueError('unresolved descriptor')
    return match[1]


def pathname(raw, base):
    if not re.fullmatch(STRING, raw):
        raise ValueError('incomplete path')
    return os.path.normpath(os.path.join(base, ast.literal_eval(raw)))


def check_path(path):
    if path == HOME or path.startswith(HOME + '/'):
        return
    raise ValueError('outside write: ' + path)


def check_fd(raw):
    name = descriptor(raw)
    if name in ('/dev/null<char 1:3>', '/dev/tty<char 5:0>', '/memfd:home-worker', '/memfd:home-worker (deleted)'):
        return
    if name.startswith(('pipe:[', 'anon_inode:[eventfd]')):
        return
    check_path(name)


def inspect(trace_dir, entry):
    files = {int(p.suffix[1:]): p for p in trace_dir.glob('pid.*')}
    seen = set()

    def visit(pid, cwd, bootstrap=False):
        if pid in seen or pid not in files:
            raise ValueError('missing or duplicate child trace')
        seen.add(pid)
        ended = False
        with files[pid].open() as stream:
            for number, line in enumerate(stream, 1):
                line = line.rstrip()
                if line.startswith('--- ') and line.endswith(' ---'):
                    continue
                if re.fullmatch(r'\+\+\+ (exited with \d+|killed by SIG\w+) \+\+\+', line):
                    ended = True
                    continue
                match = CALL.fullmatch(line)
                if ended or not match:
                    raise ValueError(f'unrecognized trace record in pid {pid} at line {number}')
                call, args, result = match.groups()
                ok = not result.startswith(('-1 ', '?'))
                if call in ('clone', 'clone3', 'vfork', 'fork'):
                    if 'CLONE_UNTRACED' in args:
                        raise ValueError('untraceable child requested')
                    if ok:
                        translated = re.search(r"/\* (\d+) in strace's PID NS \*/", result)
                        visit(int(translated[1] if translated else result), cwd, bootstrap)
                    continue
                if call == 'execve':
                    if ok:
                        exe = re.match(STRING, args)
                        if not exe:
                            raise ValueError('unresolved executable')
                        bootstrap = pathname(exe[0], cwd) in ('/tools/bwrap', '/usr/bin/bwrap')
                    continue
                if call in ('chdir', 'fchdir'):
                    if ok:
                        cwd = pathname(args, cwd) if call == 'chdir' else descriptor(args)
                    continue
                # bubblewrap constructs a new mount namespace and /dev before
                # executing the child. Audit starts again at that child's exec.
                if bootstrap or call in READ_ONLY:
                    continue
                if call in ('open', 'openat'):
                    fields = [x.strip() for x in FIELD.findall(args)]
                    index = int(call == 'openat')
                    if not re.search(r'O_(WRONLY|RDWR|CREAT|TRUNC|TMPFILE)', fields[index + 1]):
                        continue
                    target = pathname(fields[index], descriptor(fields[0]) if index else cwd)
                    if target not in ('/dev/null', '/dev/tty'):
                        check_path(target)
                    if result.startswith(('-1 EROFS', '-1 EACCES', '-1 EPERM')):
                        raise ValueError(f'write access denied at {target}')
                    if ok:
                        check_fd(result)
                elif call in PATH_ARGS:
                    fields = [x.strip() for x in FIELD.findall(args)]
                    for index in PATH_ARGS[call]:
                        base = descriptor(fields[index - 1]) if call.endswith('at') and call != 'creat' else cwd
                        check_path(pathname(fields[index], base))
                    if call == 'creat' and ok:
                        check_fd(result)
                elif call == 'copy_file_range':
                    check_fd(args.split(', ')[2])
                elif call == 'ioctl' and re.match(r'[^,]+, (?:BTRFS_IOC_CLONE or )?FICLONE,', args):
                    check_fd(args.split(',', 1)[0])
                elif call == 'utimensat' and ', NULL, [' in args:
                    check_fd(args.split(',', 1)[0])
                elif call in ('write', 'writev', 'pwrite64', 'fchmod', 'ftruncate', 'fsync',
                              'fchown', 'fsetxattr', 'fremovexattr'):
                    check_fd(args.split(',', 1)[0])
                elif call == 'mmap' and ('MAP_SHARED' not in args or 'PROT_WRITE' not in args):
                    continue
                elif call == 'mprotect':
                    # File-backed writable shared memory requires a writable
                    # open, already checked above (the fixture inherits no such fd).
                    continue
                elif call == 'fcntl' and re.match(r'[^,]+, F_(GETPIPE_SZ|GETFD|GETFL|SETFD|DUPFD|DUPFD_CLOEXEC)\b', args):
                    continue
                elif call == 'ioctl' and re.match(r'[^,]+, (TCGETS|TIOCGPGRP|TIOCGWINSZ|FIOCLEX)\b', args):
                    continue
                elif call in ('prctl', 'seccomp') or (call in ('socket', 'connect') and not ok):
                    continue
                elif call == 'socket' and args.startswith('AF_UNIX,'):
                    continue
                else:
                    raise ValueError(f'unclassified {call} in pid {pid} at line {number}')
        if not ended:
            raise ValueError('incomplete trace for pid ' + str(pid))

    roots = [pid for pid, path in files.items() if starts_with_exec(path, entry)]
    if len(roots) != 1:
        raise ValueError('missing or ambiguous entry point')
    visit(roots[0], HOME)
    if seen != files.keys():
        raise ValueError('unaccounted process traces')


def starts_with_exec(path, entry):
    with path.open() as stream:
        return stream.readline().startswith(f'execve("{entry}",')


if __name__ == '__main__':
    try:
        inspect(Path(sys.argv[1]), sys.argv[2])
    except (OSError, ValueError, IndexError, SyntaxError) as error:
        sys.exit(f'Home trace rejected: {error}')
