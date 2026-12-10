"""Launch installer children with a clean environment and one optional writable stage."""
import ctypes
import os
import platform
import signal
from pathlib import Path
import subprocess


def socket_filter(online):
    # bubblewrap unshares abstract Unix sockets. Also exclude pathname sockets,
    # including agents and service endpoints on read-only filesystem mounts.
    import errno
    import socket
    sc = ctypes.CDLL('libseccomp.so.2')
    sc.seccomp_init.argtypes = [ctypes.c_uint32]
    sc.seccomp_init.restype = ctypes.c_void_p
    sc.seccomp_release.argtypes = [ctypes.c_void_p]
    sc.seccomp_rule_add_array.argtypes = [ctypes.c_void_p, ctypes.c_uint32, ctypes.c_int,
                                          ctypes.c_uint, ctypes.c_void_p]
    sc.seccomp_export_bpf.argtypes = [ctypes.c_void_p, ctypes.c_int]
    sc.seccomp_syscall_resolve_name.argtypes = [ctypes.c_char_p]
    ctx = sc.seccomp_init(0x7fff0000)  # SCMP_ACT_ALLOW
    if not ctx:
        raise OSError('Cannot initialize the child socket filter')
    class Arg(ctypes.Structure):
        _fields_ = [('arg', ctypes.c_uint), ('op', ctypes.c_uint),
                    ('value', ctypes.c_uint64), ('unused', ctypes.c_uint64)]
    try:
        for name in (b'socket', b'io_uring_setup', b'socketcall'):
            nr = sc.seccomp_syscall_resolve_name(name)
            if nr < 0:
                continue
            args = []
            if name == b'socket' and online:
                args = [Arg(0, 4, socket.AF_UNIX, 0)]  # SCMP_CMP_EQ
            arg = ctypes.byref(args[0]) if args else None
            if sc.seccomp_rule_add_array(ctx, 0x50000 | errno.EPERM, nr, len(args), arg) != 0:
                raise OSError('Cannot restrict installer child sockets')
        fd = os.memfd_create('home-worker')
        if sc.seccomp_export_bpf(ctx, fd) != 0:
            os.close(fd)
            raise OSError('Cannot export the child socket filter')
        os.lseek(fd, 0, os.SEEK_SET)
        return fd
    finally:
        sc.seccomp_release(ctx)


def worker(command, env, cwd, stage=None, *, step, online=False, interactive=False):
    fd = None
    if platform.system() == 'Linux':
        bwrap = '/usr/bin/bwrap'
        if not os.access(bwrap, os.X_OK):
            # Disposable smoke namespaces mount the packaged binary read-only.
            fixture = Path('/tools/bwrap')
            if fixture.is_file() and os.statvfs(fixture).f_flag & os.ST_RDONLY:
                bwrap = str(fixture)
        if not os.access(bwrap, os.X_OK):
            raise ValueError('Home setup requires bubblewrap (bwrap)')
        fd = socket_filter(online)
        prefix = [bwrap, '--die-with-parent', '--unshare-all']
        if online:
            prefix += ['--share-net']
        prefix += ['--ro-bind', '/', '/', '--dev', '/dev', '--proc', '/proc',
                   '--seccomp', str(fd)]
        if stage:
            prefix += ['--bind', str(stage), str(stage)]
        prefix += ['--']
    elif platform.system() == 'Darwin':
        policy = ('(version 1)(allow default)(deny file-write*)(deny network*)'
                  '(deny mach-register)(deny appleevent-send)(deny mach-lookup)'
                  '(allow file-write-data (literal "/dev/null"))')
        prefix = ['/usr/bin/sandbox-exec']
        if stage:
            prefix += ['-D', f'STAGE={stage}']
            policy += '(allow file-write* (subpath (param "STAGE")))'
        if online:
            policy += '(allow network-outbound (remote tcp))'
        prefix += ['-p', policy]
    else:
        raise ValueError('Unsupported home sandbox on this OS')
    try:
        return subprocess.run(prefix + command, env=env, cwd=cwd, check=True,
                              stdin=None if interactive else subprocess.DEVNULL,
                              stdout=subprocess.PIPE, close_fds=True,
                              pass_fds=(fd,) if fd is not None else ()).stdout
    except subprocess.CalledProcessError as error:
        if error.returncode in (-signal.SIGINT, 128 + signal.SIGINT):
            raise KeyboardInterrupt from None
        if error.returncode < 0:
            raise ValueError(f'{step} stopped by signal {-error.returncode}.') from None
        raise ValueError(f'{step} failed (exit status {error.returncode}).') from None
    finally:
        if fd is not None:
            os.close(fd)
