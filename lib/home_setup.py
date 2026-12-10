"""Coordinate the Bash installer, disposable workers and managed home changes."""
import contextlib
import fcntl
import os
from pathlib import Path
import pwd
import resource
import socket
import stat
import subprocess
import sys
import tempfile
from typing import NamedTuple
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'lib'))
from home_files import Changes, HomeFiles, NEW_DIRECTORY
from home_worker import worker


class HomePlan(NamedTuple):
    description: str
    role: str
    identity: str
    shell: str
    activate: str
    preview: str
    reset: str
    actions: str
    groups: str
    choices: str


def read_home_plan(raw, preview, reset):
    # lib/install-home.sh can be from a newer fast-forward. Check its v1
    # response before interpreting any choices or publishing the revision.
    fields = raw.decode().split('\0')
    if fields.pop() or len(fields) != len(HomePlan._fields):
        raise ValueError('Incompatible home plan: expected the NUL-terminated v1 record')
    plan = HomePlan(*fields)
    if plan.identity not in ('work', 'personal', 'unknown') or plan.activate not in ('0', '1'):
        raise ValueError('Incompatible home plan: invalid identity or shell activation')
    if plan.preview != str(int(preview)) or plan.reset != str(int(reset)):
        raise ValueError('Incompatible home plan: preview or reset differs from the request')
    return plan


def tree(root, directories=False):
    """Walk in parent-first order, treating directory symlinks as leaves."""
    if not root.is_dir():
        return
    def fail(error):
        raise error
    for directory, dirs, names in os.walk(root, onerror=fail):
        for name in sorted(dirs.copy()):
            path = Path(directory, name)
            if path.is_symlink():
                dirs.remove(name)
                yield path
            elif directories:
                yield path
        for name in sorted(names):
            yield Path(directory, name)


def write_stage(path, entry):
    path.parent.mkdir(parents=True, exist_ok=True)
    kind, mode, data = entry
    if kind == 'dir':
        path.mkdir()
    elif kind == 'link':
        path.symlink_to(data)
    else:
        path.write_bytes(data)
        path.chmod(mode)


def stage_state(path, directories=False):
    info = path.lstat()
    if directories and stat.S_ISDIR(info.st_mode):
        return NEW_DIRECTORY
    if stat.S_ISLNK(info.st_mode):
        return ('link', 0, os.readlink(path))
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
        raise ValueError(f'Unsupported staged file: {path.name}')
    return ('file', stat.S_IMODE(info.st_mode), path.read_bytes())


def environment(home):
    keys = ('PATH', 'LANG', 'LC_ALL', 'TERM', 'XDG_CURRENT_DESKTOP', 'XDG_CONFIG_HOME',
            'DOTFILES_NONINTERACTIVE', 'DOTFILES_YES', 'DOTFILES_ANSWERS_FILE')
    env = {k: os.environ[k] for k in keys if k in os.environ}
    env.update(HOME=str(home), GIT_CONFIG_NOSYSTEM='1', GIT_TERMINAL_PROMPT='0')
    return env


class Checkout(NamedTuple):
    path: Path    # Permanent location under the account home.
    source: Path  # Revision to read during this run.


def https_resolve_options(remote):
    """Supply libcurl with addresses while leaving the HTTPS URL and TLS checks intact."""
    if not remote.lower().startswith('https://'):
        return []
    url = urlsplit(remote)
    host = url.hostname
    if not host or ':' in host:  # An IPv6 literal already needs no DNS.
        return []
    port = url.port or 443
    endpoints = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
    addresses = []
    for family, _, _, _, address in endpoints:
        ip = f'[{address[0]}]' if family == socket.AF_INET6 else address[0]
        if ip not in addresses:
            addresses.append(ip)
    return ['-c', f'http.curloptResolve={host}:{port}:{",".join(addresses)}']


def fast_forward(root, changes, stage, env):
    files = changes.files
    if not (root / '.git').is_dir() or (root / '.git').is_symlink():
        raise ValueError('Update requires a standalone clone inside the account home')
    for special in ('commondir', 'worktrees', 'objects/info/alternates', 'index.lock'):
        if (root / '.git' / special).exists():
            raise ValueError(f'Cannot stage this checkout: .git/{special}')
    print(f'[ .. ] Checking {root.name} for updates...', flush=True)
    staged = stage / 'checkout'
    staged.mkdir()
    original = {}
    for path in tree(root, directories=True):
        rel = path.relative_to(root)
        entry = files.state(path, directories=True)
        if entry is None:
            raise ValueError(f'Checkout changed while reading {rel}. Retry the update.')
        if rel.parts[0] == '.git' and entry[0] == 'link':
            raise ValueError(f'Refusing redirected Git metadata: {rel}')
        original[rel] = entry
        write_stage(staged / rel, entry)
    git_env = dict(env, HOME=str(stage), TMPDIR=str(stage), GIT_CONFIG_GLOBAL='/dev/null')
    git = ['git', '-c', 'core.hooksPath=/dev/null', '-c', 'core.fsmonitor=false',
           '-c', 'gc.auto=0', '-c', 'maintenance.auto=false', '-c', 'protocol.allow=never',
           '-c', 'protocol.file.allow=always', '-c', 'protocol.https.allow=always',
           '-c', 'protocol.ssh.allow=always', '-c', 'fetch.writeCommitGraph=false',
           '-C', str(staged)]
    index = worker(git + ['ls-files', '--cached', '-z'], git_env, staged, stage, step='Reading the Git index')
    tracked = {Path(os.fsdecode(name)) for name in index.split(b'\0') if name}
    if sys.platform == 'darwin':
        # Ask Git which upstream pull will use, including local URL rewrites.
        # Only the trusted caller looks up its hostname. Git and hooks retain
        # the sandbox's denial of host service sockets and Mach lookups.
        remote = worker(git + ['ls-remote', '--get-url'], git_env, staged, stage, step='Reading the Git remote')
        git += https_resolve_options(os.fsdecode(remote).rstrip('\n'))
    worker(git + ['pull', '--no-rebase', '--ff-only'], git_env, staged, stage,
           step=f'Updating {root.name}', online=True)
    updated = {}
    remaining = set(original)
    # Apply refs after the corresponding objects and working tree contents.
    def order(path):
        rel = path.relative_to(staged)
        return (rel.parts[:2] == ('.git', 'refs') or str(rel) == '.git/HEAD', str(rel))
    for path in sorted(tree(staged, directories=True), key=order):
        rel = path.relative_to(staged)
        remaining.discard(rel)
        value = stage_state(path, directories=True)
        old = original.get(rel)
        if old and old[0] == value[0] == 'dir':
            continue
        if value != old:
            updated[rel] = old, value
    for rel in remaining:
        updated[rel] = original[rel], None
    for rel, (old, new) in updated.items():
        if old and old[0] != 'dir' and rel.parts[0] != '.git' and rel not in tracked:
            raise ValueError(f'Update would overwrite an untracked checkout file: {rel}')
        changes.entries[root / rel] = old, new
    return Checkout(root, staged)


def content(files, path):
    state = files.state(path)
    if state is None:
        return b'', 0o600
    if state[0] != 'file':
        raise ValueError(f'Expected a local file at {path}')
    return state[2], state[1]


def localrc_target(files, path):
    if path.is_symlink():
        target = path.resolve(strict=True)
        if not target.is_relative_to(files.home):
            raise ValueError(f'Local settings point outside the account home: {path}')
        return target
    return path


def secure_localrc(changes, source):
    home = changes.files.home
    path = home / '.localrc'
    for candidate in [path, *sorted(home.glob('.localrc.*'))]:
        target = localrc_target(changes.files, candidate)
        if candidate != path and target.is_dir():
            continue
        state = changes.after(target)
        if state is None:
            if candidate != path:
                continue
            data, mode = (source / '.localrc.example').read_bytes(), 0o600
        elif state[0] == 'file':
            _, mode, data = state
        else:
            raise ValueError(f'Expected a local settings file at {target}')
        changes.add(target, ('file', mode & 0o700, data))


def configure(changes, conf, role, identity, choices):
    data, mode = content(changes.files, conf)
    managed_keys = tuple((choice.split('=')[0] + '=').encode() for choice in choices)
    lines = [line for line in data.splitlines(keepends=True)
             if not line.startswith((b'role=', b'profile=', *managed_keys))]
    remaining = b''.join(lines)
    if remaining and not remaining.endswith(b'\n'):
        remaining += b'\n'
    changes.add(conf, ('file', mode, remaining + ('\n'.join([f'profile={identity}', f'role={role}', *choices]) + '\n').encode()))


def shell_config(changes, shell, activate):
    home = changes.files.home
    path = home / '.zshrc'
    state = changes.files.state(path)
    if state and state[0] == 'link':
        if state[2] != str(ROOT / 'zsh/zshrc.symlink'):
            raise ValueError(f'Refusing to replace unrelated link {path}')
        data, mode = b'', 0o600
    else:
        data, mode = content(changes.files, path)
    marker = b'# Managed by dotfiles: shell startup\n'
    legacy = b'# Machine-local stub (untracked). Installers such as locstat append below.\n'
    configs = {'zsh/zshrc.symlink', 'zsh/profiles/kali-study.zsh'}
    if shell not in configs:
        raise ValueError(f'Unknown managed shell: {shell}')
    def source_line(config):
        location = f'$HOME/{ROOT.relative_to(home)}/{config}'
        return f'[ -r "{location}" ] && source "{location}"\n'.encode()
    managed = {marker, legacy, *(source_line(config) for config in configs)}
    kept = b''.join(line for line in data.splitlines(keepends=True) if line not in managed)
    if activate:
        block = marker + source_line(shell)
        if shell == 'zsh/zshrc.symlink':
            kept = block + kept
        else:
            if kept and not kept.endswith(b'\n'):
                kept += b'\n'
            kept += block
    if kept or state:
        changes.add(path, ('file', mode, kept))


def links(changes, config, groups, source_root):
    desired = {}
    for source in tree(source_root / '.config'):
        rel = source.relative_to(source_root / '.config')
        if rel.parts[0] not in groups or '.backup' in source.name:
            continue
        desired[config / rel] = ('link', 0, str(ROOT / '.config' / rel))
    parents = {parent for dest in desired for parent in dest.parents}
    obsolete_dirs = set()
    # A legacy linker had no manifest. Recognize its exact destination/source
    # pair, including links whose source disappeared during a fast-forward.
    # Only visit folders supplied by the old or incoming repo revision.
    directories = {p.name for base in (ROOT, source_root) for p in (base / '.config').iterdir()}
    for name in sorted(directories):
        directory = config / name
        if directory.is_symlink() or not directory.is_dir():
            continue
        with changes.files.parent(directory / 'entry'):
            pass
        for dest in tree(directory):
            if not dest.is_symlink() or dest in desired:
                continue
            rel = dest.relative_to(config)
            if os.readlink(dest) != str(ROOT / '.config' / rel):
                continue
            changes.add(dest, NEW_DIRECTORY if dest in parents else None)
            # Only prune a directory when an incoming leaf needs its place
            # and it held a repo-owned link. Apply checks for local siblings.
            branch = []
            for parent in dest.parents:
                branch.append(parent)
                if parent in desired:
                    obsolete_dirs.update(branch)
                    break
                if parent == directory:
                    break
    for path in obsolete_dirs - desired.keys():
        changes.add(path, None, directories=True)
    for dest, value in desired.items():
        collapsing = dest in obsolete_dirs
        old = changes.before(dest, directories=collapsing)
        if old is not None and old != value and not collapsing:
            changes.backup(dest, old)
        changes.add(dest, value, directories=collapsing)
    if 'hypr' in groups:
        stub = config / 'hypr/hyprland.lua'
        old = changes.files.state(stub)
        lines = old[2].splitlines() if old and old[0] == 'file' else []
        if b'require("main")' in lines:
            return
        autogenerated = any(line.split(b'=', 1)[0].strip() == b'autogenerated' for line in lines if b'=' in line)
        if old and not autogenerated:
            changes.backup(stub, old)
        changes.add(stub, ('file', 0o600, b'require("main")\n'))


def agent_links(changes, config):
    home = changes.files.home
    agents = home / '.agents'
    if not (agents / 'AGENTS.md').is_file() or not (agents / 'skills').is_dir():
        return
    desired = {home / '.claude/CLAUDE.md': agents / 'AGENTS.md',
               home / '.codex/AGENTS.md': agents / 'AGENTS.md',
               config / 'opencode/AGENTS.md': agents / 'AGENTS.md'}
    for dest in (home / '.claude/skills', home / '.codex/skills'):
        if dest.parent.name == '.claude' and (dest.is_symlink() or not dest.is_dir()):
            desired[dest] = agents / 'skills'
            continue
        for skill in (agents / 'skills').iterdir():
            if skill.is_dir():
                desired[dest / skill.name] = skill
        if dest.is_dir() and not dest.is_symlink():
            for link in dest.iterdir():
                if link.is_symlink() and not link.exists() and os.readlink(link) == str(agents / 'skills' / link.name):
                    changes.add(link, None)
    for dest, source in desired.items():
        if not os.path.lexists(dest):
            changes.add(dest, ('link', 0, str(source)))


def stage_git_settings(changes, stage, env, source, interactive):
    home = changes.files.home
    for name in ('.gitconfig', '.gitconfig.local'):
        state = changes.files.state(home / name)
        if state is not None:
            if state[0] != 'file':
                raise ValueError(f'Review symlinked {name} before applying Git settings')
            write_stage(stage / name, state)
    git_env = dict(env, TMPDIR=str(stage), DOTFILES=str(source),
                   DOTFILES_GIT_STAGE=str(stage), GIT_CONFIG_GLOBAL=str(stage / '.gitconfig'))
    worker(['bash', str(source / 'git/install.sh')], git_env, stage, stage,
           step='Git configuration', interactive=interactive)
    for path in stage.glob('.gitconfig*'):
        entry = stage_state(path)
        if entry[0] != 'file':
            raise ValueError('Expected staged Git settings to be a regular file')
        changes.add(home / path.name, entry)


def private_checkout(changes, scratch, env, updating):
    home = changes.files.home
    root = Path(os.environ.get('DOTFILES_PRIVATE') or home / '.dotfiles-private')
    relative = root.relative_to(home)
    if '..' in relative.parts or root.is_relative_to(ROOT) or ROOT.is_relative_to(root):
        raise ValueError('Use a separate private checkout inside the account home')
    if root.is_dir():
        with changes.files.parent(root / 'install'):
            pass
        if updating and os.path.lexists(root / '.git'):
            return fast_forward(root, changes, scratch(), env)
    return Checkout(root, root)


def optional_hook(changes, stage, command, env, public, private):
    home = changes.files.home
    script = private.source / command
    if not os.access(script, os.X_OK):
        script = private.source / 'install'
    if not os.access(script, os.X_OK):
        print(f'[ !! ] Skipping private setup: no executable {command} script' +
              (' or install fallback' if command == 'update' else '') +
              f' in {private.path}.')
        return
    work = stage / 'home'
    work.mkdir()
    temp = stage / 'tmp'
    temp.mkdir()
    for name in ('.localrc', '.zshrc', '.gitconfig', '.gitconfig.local'):
        target = home / name
        if name == '.localrc':
            target = localrc_target(changes.files, target)
        entry = changes.after(target)
        if entry and entry[0] == 'file':
            write_stage(work / name, entry)
    # Hooks read the incoming trees. Only their separate scratch home is
    # writable. Translate both spellings of each checkout when exporting links.
    locations = {}
    scratch_dirs = [stage]
    for alias, checkout in (('.dotfiles', public), ('.dotfiles-private', private)):
        (work / alias).symlink_to(checkout.source)
        locations[work / alias] = checkout.path
        locations[checkout.source] = checkout.path
        if checkout.source != checkout.path:
            scratch_dirs.append(checkout.source.parent)
    locations[work] = home
    child_env = dict(env, HOME=str(work), TMPDIR=str(temp), DOTFILES=str(public.source),
                     DOTFILES_PRIVATE=str(private.source), XDG_CONFIG_HOME=str(work / '.config'))
    print(f'[ .. ] Running your private {script.name} script...', flush=True)
    worker(['bash', str(script)], child_env, work, stage, step=f'Private {script.name} script')
    for path in tree(work):
        rel = path.relative_to(work)
        if rel.parts[0] in ('.dotfiles', '.dotfiles-private'):
            continue
        dest = home / rel
        entry = stage_state(path)
        if entry[0] == 'link':
            target = Path(os.path.abspath(path.parent / entry[2]))
            for source, permanent in locations.items():
                if target.is_relative_to(source):
                    target = permanent / target.relative_to(source)
                    break
            resolved = target.resolve()
            # A symlink in the incoming tree can differ from the live one.
            if not path.resolve().is_relative_to(home) or not resolved.is_relative_to(home):
                raise ValueError(f'Private hook proposed a link outside the home: {rel}')
            if any(resolved.is_relative_to(folder) or target.is_relative_to(folder) for folder in scratch_dirs):
                raise ValueError(f'Private hook link refers to scratch space: {rel}')
            value = str(target) if os.path.isabs(entry[2]) else os.path.relpath(target, dest.parent)
            entry = ('link', 0, value)
        elif any(os.fsencode(folder) in entry[2] for folder in scratch_dirs):
            raise ValueError(f'Private hook output refers to scratch space: {rel}')
        if rel == Path('.localrc') and entry[0] == 'file':
            dest = localrc_target(changes.files, dest)
            entry = ('file', entry[1] & 0o700, entry[2])
        old = changes.files.state(dest)
        if old is not None and old != entry and dest not in changes.entries:
            changes.backup(dest, old)
        changes.add(dest, entry)


def ssh_key(changes, stage, env):
    key = changes.files.home / '.ssh/id_ed25519'
    public = key.with_suffix('.pub')
    if changes.files.state(key) and changes.files.state(public):
        print('[ OK ] Keeping the existing SSH key pair.', flush=True)
        return
    if changes.files.state(key) or changes.files.state(public):
        raise ValueError('Check ~/.ssh/id_ed25519 and its .pub file. One is missing. Both were left untouched.')
    if not sys.stdin.isatty():
        raise ValueError('SSH key generation needs a terminal for the passphrase')
    child = dict(env, HOME=str(stage), TMPDIR=str(stage))
    print('[ .. ] Generating an SSH key pair...', flush=True)
    worker(['ssh-keygen', '-t', 'ed25519', '-f', str(stage / key.name)], child, stage, stage,
           step='SSH key generation', interactive=True)
    for path in (key, public):
        changes.add(path, stage_state(stage / path.name))


def check_output_descriptors(home):
    rejected = False
    for fd in (1, 2):
        info = os.fstat(fd)
        # Terminals, anonymous pipes and /dev/null are reporting channels.
        allowed = os.isatty(fd) or os.path.samestat(info, os.stat('/dev/null'))
        if stat.S_ISFIFO(info.st_mode):
            if sys.platform == 'darwin':
                try:
                    fcntl.fcntl(fd, 50, bytes(1024))
                except OSError:
                    allowed = True  # anonymous pipe, no filesystem path
            else:
                allowed = os.readlink(f'/proc/self/fd/{fd}').startswith('pipe:[')
        if stat.S_ISREG(info.st_mode) and info.st_nlink == 1:
            if sys.platform == 'darwin':
                name = os.fsdecode(fcntl.fcntl(fd, 50, bytes(1024)).split(b'\0', 1)[0])  # F_GETPATH
            else:
                name = os.readlink(f'/proc/self/fd/{fd}')
            path = Path(name)
            if path.is_absolute() and path.is_relative_to(home) and path.exists():
                files = HomeFiles(home)
                try:
                    files.check_home_mount()
                    with files.parent(path) as (parent, leaf):
                        allowed = os.path.samestat(info, os.stat(leaf, dir_fd=parent, follow_symlinks=False))
                        files.check_fd(fd)
                except (ValueError, OSError):
                    allowed = False
                finally:
                    os.close(files.fd)
        if not allowed:
            replacement = os.open('/dev/null', os.O_WRONLY)
            os.dup2(replacement, fd)
            os.close(replacement)
            rejected = True
    if rejected:
        raise ValueError('Refusing an output descriptor outside the home; use a terminal or pipe')


def main():
    home = Path(pwd.getpwuid(os.getuid()).pw_dir).resolve()
    limit = resource.getrlimit(resource.RLIMIT_NOFILE)[0]
    os.closerange(3, limit if limit != resource.RLIM_INFINITY else os.sysconf('SC_OPEN_MAX'))
    check_output_descriptors(home)
    if os.getuid() == 0 or os.getuid() != os.geteuid() or os.getgid() != os.getegid():
        raise ValueError('Run home setup as your own unprivileged user')
    command, *args = sys.argv[1:]
    preview = '--preview' in args or any(a in ('--help', '-h') for a in args)
    if '--help' in args or '-h' in args:
        print(f'Usage: ./{command} [--preview] [--forget-answers] [--yes]')
        if command == 'install':
            print('  [--role default|kali-study] [--identity work|personal]')
            print('  [--private-hook | --no-private-hook] [--ssh-key | --no-ssh-key]')
        print('--preview shows the current choices and home changes without applying them.')
        return
    if Path(os.environ.get('HOME', '')) != home:
        raise ValueError('HOME must be the invoking account home')
    ROOT.relative_to(home)
    if ROOT == home:
        raise ValueError('Use a checkout in a subdirectory of the account home')
    config = Path(os.environ.get('XDG_CONFIG_HOME') or home / '.config')
    if not config.is_absolute() or '..' in config.parts:
        raise ValueError('Invalid XDG_CONFIG_HOME')
    config.relative_to(home)
    files = HomeFiles(home)
    env = environment(home)
    env['DOTFILES_COMMAND'] = command
    env['DOTFILES_HOME_PLAN_VERSION'] = '1'
    interactive = (sys.stdin.isatty() and not preview and command == 'install'
                   and not any(a in ('--yes', '-y') for a in args)
                   and not any(env.get(k) == '1' for k in ('DOTFILES_YES', 'DOTFILES_NONINTERACTIVE')))
    with contextlib.ExitStack() as stack:
        stack.callback(os.close, files.fd)
        files.check_home_mount()
        fcntl.flock(files.fd, fcntl.LOCK_EX)
        # Inspect the checkout and config parents against the account's mount.
        with files.parent(ROOT / 'install'):
            pass
        files.state(config / 'dotfiles/machine.conf')
        def scratch():
            return Path(stack.enter_context(tempfile.TemporaryDirectory(dir=home)))
        changes = Changes(files)
        updating = command == 'update' and not preview
        public = fast_forward(ROOT, changes, scratch(), env) if updating else Checkout(ROOT, ROOT)
        source = public.source
        raw = worker(['bash', str(source / 'lib/install-home.sh'), *args], env, source,
                     step='Reading installer choices', interactive=interactive)
        plan = read_home_plan(raw, preview, '--forget-answers' in args)
        for line in plan.description.splitlines():
            print(f'[ .. ] {line}', flush=True)
        actions = plan.actions.split()
        if 'private_hook' in actions:
            private = private_checkout(changes, scratch, env, updating)
        configure(changes, config / 'dotfiles/machine.conf', plan.role, plan.identity, plan.choices.split())
        shell_config(changes, plan.shell, plan.activate == '1')
        links(changes, config, plan.groups.split(), source)
        if 'agents' in actions:
            agent_links(changes, config)
        if 'localrc' in actions:
            secure_localrc(changes, source)
        if plan.reset == '1':
            changes.add(Path(env.get('DOTFILES_ANSWERS_FILE', ROOT / 'cache/install-answers')), None)
        changes.report()
        if preview:
            return
        if interactive:
            answer = input('[ ?? ] Save these choices and apply home changes? [y/N, Enter skips] ')
            if answer.strip().lower() not in ('y', 'yes'):
                print('[ .. ] Setup skipped. No changes applied.', flush=True)
                return
        if 'git' in actions:
            print('[ .. ] Preparing your Git aliases and defaults...', flush=True)
            stage_git_settings(changes, scratch(), env, source, interactive)
        if 'ssh_key' in actions:
            ssh_key(changes, scratch(), env)
        if 'private_hook' in actions:
            optional_hook(changes, scratch(), command, env, public, private)
        changed = bool(changes.entries)
        if changed:
            print('[ .. ] Applying changes to your home directory...', flush=True)
        changes.apply()
        if 'private_hook' in actions and 'agents' in actions:
            refreshed = Changes(files)
            agent_links(refreshed, config)
            if refreshed.entries:
                print('[ .. ] Linking agent instructions and skills...', flush=True)
                changed = True
            refreshed.apply()

    result = 'Home update complete.' if updating else 'Home setup complete.'
    if not changed:
        result += ' Everything was already up to date.'
    print(f'[ OK ] {result}', flush=True)


if __name__ == '__main__':
    try:
        main()
    except (KeyboardInterrupt, EOFError):
        print('\n[ !! ] Home setup cancelled.', file=sys.stderr)
        sys.exit(130)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f'[FAIL] Home setup stopped: {error}')
