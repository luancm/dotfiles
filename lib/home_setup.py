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
import time
from typing import NamedTuple
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'lib'))
from home_files import Changes, HomeFiles, NEW_DIRECTORY
from home_worker import ensure_linux_sandbox, worker
from ui import create_ui
from ui.home_review import review_home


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
    keys = ('PATH', 'LANG', 'LC_ALL', 'TERM', 'TERM_PROGRAM', 'COLORTERM',
            'NO_COLOR', 'DOTFILES_UI', 'DOTFILES_UI_ASCII', 'DOTFILES_VERBOSE',
            'XDG_CURRENT_DESKTOP', 'XDG_CONFIG_HOME',
            'DOTFILES_NONINTERACTIVE', 'DOTFILES_YES', 'DOTFILES_ANSWERS_FILE',
            'DOTFILES_WIZARD_RESUME', 'DOTFILES_SEED_ROLE',
            'DOTFILES_SEED_IDENTITY', 'DOTFILES_SEED_CHOICES',
            'DOTFILES_START_STEP')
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


def fast_forward(root, changes, stage, env, ui=None):
    files = changes.files
    if not (root / '.git').is_dir() or (root / '.git').is_symlink():
        raise ValueError('Update requires a standalone clone inside the account home')
    for special in ('commondir', 'worktrees', 'objects/info/alternates', 'index.lock'):
        if (root / '.git' / special).exists():
            raise ValueError(f'Cannot stage this checkout: .git/{special}')
    if ui is not None:
        ui.step(f'Checking {root.name} for updates...')
    else:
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


def localrc_file(changes, path):
    """Resolve the settings file against any links and files staged by a hook."""
    target = path
    state = changes.after(target, directories=True)
    seen = set()
    while state and state[0] == 'link':
        if target in seen:
            raise ValueError(f'Local settings contain a circular link: {path}')
        seen.add(target)
        link = target.parent / state[2]
        target = link.parent.resolve() / link.name
        if not target.is_relative_to(changes.files.home):
            raise ValueError(f'Local settings point outside the account home: {path}')
        state = changes.after(target, directories=True)
        if state is None:
            raise ValueError(f'Local settings link has no target: {path}')
    return target, state


def secure_localrc(changes, source):
    home = changes.files.home
    path = home / '.localrc'
    backups = set(home.glob('.localrc.*'))
    backups.update(p for p in changes.entries if p.parent == home and p.name.startswith('.localrc.'))
    for candidate in [path, *sorted(backups)]:
        target, state = localrc_file(changes, candidate)
        if state is None:
            if candidate != path:
                continue
            data, mode = (source / '.localrc.example').read_bytes(), 0o600
        elif state[0] == 'file':
            _, mode, data = state
        elif state[0] == 'dir' and candidate != path:
            continue
        else:
            raise ValueError(f'Expected a local settings file at {target}')
        changes.add(target, ('file', mode & 0o700, data))


def configure(changes, conf, role, identity, choices):
    data, mode = content(changes.files, conf)
    choices = [choice for choice in choices if not choice.startswith('home_localrc=')]
    managed_keys = tuple((choice.split('=')[0] + '=').encode() for choice in choices)
    lines = [line for line in data.splitlines(keepends=True)
             if not line.startswith((b'role=', b'profile=', b'home_localrc=', *managed_keys))]
    remaining = b''.join(lines)
    if remaining and not remaining.endswith(b'\n'):
        remaining += b'\n'
    changes.add(conf, ('file', mode, remaining + ('\n'.join([f'profile={identity}', f'role={role}', *choices]) + '\n').encode()))


def shell_config(changes, shell, activate, *, checkout=None):
    checkout = ROOT if checkout is None else checkout
    home = changes.files.home
    path = home / '.zshrc'
    state = changes.files.state(path)
    if state and state[0] == 'link':
        if state[2] != str(checkout / 'zsh/zshrc.symlink'):
            raise ValueError(f'Refusing to replace unrelated link {path}')
        data, mode = b'', 0o600
    else:
        data, mode = content(changes.files, path)
    marker = b'# Managed by dotfiles: shell startup\n'
    legacy = b'# Machine-local stub (untracked). Installers such as locstat append below.\n'
    configs = {
        'zsh/zshrc.symlink',
        'zsh/profiles/mac-work.zsh',
        'zsh/profiles/kali-study.zsh',
        'zsh/profiles/headless-ssh.zsh',
    }
    if shell not in configs:
        raise ValueError(f'Unknown managed shell: {shell}')
    def source_line(config):
        location = f'$HOME/{checkout.relative_to(home)}/{config}'
        return f'[ -r "{location}" ] && source "{location}"\n'.encode()
    managed = {marker, legacy, *(source_line(config) for config in configs)}
    kept = b''.join(line for line in data.splitlines(keepends=True) if line not in managed)
    if activate:
        block = marker + source_line(shell)
        if shell in ('zsh/zshrc.symlink', 'zsh/profiles/mac-work.zsh'):
            kept = block + kept
        else:
            if kept and not kept.endswith(b'\n'):
                kept += b'\n'
            kept += block
    if kept or state:
        changes.add(path, ('file', mode, kept))


def links(changes, config, groups, source_root, *, checkout=None):
    checkout = ROOT if checkout is None else checkout
    desired = {}
    for source in tree(source_root / '.config'):
        rel = source.relative_to(source_root / '.config')
        if rel.parts[0] not in groups or '.backup' in source.name:
            continue
        desired[config / rel] = ('link', 0, str(checkout / '.config' / rel))
    parents = {parent for dest in desired for parent in dest.parents}
    obsolete_dirs = set()
    # A legacy linker had no manifest. Recognize its exact destination/source
    # pair, including links whose source disappeared during a fast-forward.
    # Only visit folders supplied by the old or incoming repo revision.
    directories = {p.name for base in (checkout, source_root) for p in (base / '.config').iterdir()}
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
            if os.readlink(dest) != str(checkout / '.config' / rel):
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
            changes.note_unchanged(stub, 'file')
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
        elif dest.is_symlink() and os.readlink(dest) == str(source):
            changes.note_unchanged(dest, 'link')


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


def private_checkout(changes, scratch, env, updating, ui=None):
    home = changes.files.home
    root = Path(os.environ.get('DOTFILES_PRIVATE') or home / '.dotfiles-private')
    relative = root.relative_to(home)
    if '..' in relative.parts or root.is_relative_to(ROOT) or ROOT.is_relative_to(root):
        raise ValueError('Use a separate private checkout inside the account home')
    if root.is_dir():
        with changes.files.parent(root / 'install'):
            pass
        if updating and os.path.lexists(root / '.git'):
            return fast_forward(root, changes, scratch(), env, ui=ui)
    return Checkout(root, root)


def optional_hook(changes, stage, command, env, public, private, ui=None):
    home = changes.files.home
    script = private.source / command
    if not os.access(script, os.X_OK):
        script = private.source / 'install'
    if not os.access(script, os.X_OK):
        msg = (f'Skipping private setup: no executable {command} script'
               + (' or install fallback' if command == 'update' else '')
               + f' in {private.path}.')
        if ui is not None:
            ui.warn(msg)
        else:
            print(f'[ !! ] {msg}')
        return False
    work = stage / 'home'
    work.mkdir()
    temp = stage / 'tmp'
    temp.mkdir()
    for name in ('.localrc', '.zshrc', '.gitconfig', '.gitconfig.local'):
        target = home / name
        if name == '.localrc':
            _, entry = localrc_file(changes, target)
        else:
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
    if ui is None:
        print(f'[ .. ] Running your private {script.name} script...', flush=True)
    elif ui.style == 'plain':
        ui.step(f'Running your private {script.name} script...')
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
            dest, _ = localrc_file(changes, dest)
            entry = ('file', entry[1] & 0o700, entry[2])
        old = changes.files.state(dest)
        if old is not None and old != entry and dest not in changes.entries:
            changes.backup(dest, old)
        changes.add(dest, entry)
    secure_localrc(changes, public.source)
    return True


def ssh_key(changes, stage, env, ui=None):
    key = changes.files.home / '.ssh/id_ed25519'
    public = key.with_suffix('.pub')
    if changes.files.state(key) and changes.files.state(public):
        if ui is not None:
            ui.step('Keeping the existing SSH key pair.', status='ok')
        else:
            print('[ OK ] Keeping the existing SSH key pair.', flush=True)
        return
    if changes.files.state(key) or changes.files.state(public):
        raise ValueError('Check ~/.ssh/id_ed25519 and its .pub file. One is missing. Both were left untouched.')
    if not sys.stdin.isatty():
        raise ValueError('SSH key generation needs a terminal for the passphrase')
    child = dict(env, HOME=str(stage), TMPDIR=str(stage))
    if ui is not None:
        ui.step('Generating an SSH key pair...')
    else:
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


def _parse_machine_conf(conf_state):
    role = ''
    identity = ''
    if conf_state and conf_state[0] == 'file':
        for line in conf_state[2].decode(errors='ignore').splitlines():
            if line.startswith('role='):
                role = line.split('=', 1)[1].strip()
            elif line.startswith('profile='):
                identity = line.split('=', 1)[1].strip()
    return role, identity


def _banner_pills(conf_state, worker_args, preview):
    saved_role, saved_identity = _parse_machine_conf(conf_state)
    cli_role = ''
    cli_identity = ''
    change_profile = '--change-profile' in worker_args
    change_identity = '--change-identity' in worker_args
    for i, arg in enumerate(worker_args):
        if arg == '--role' and i + 1 < len(worker_args):
            cli_role = worker_args[i + 1]
        elif arg == '--identity' and i + 1 < len(worker_args):
            cli_identity = worker_args[i + 1]

    role = cli_role or ('' if change_profile else saved_role)
    identity = cli_identity or ('' if change_identity else saved_identity)
    pills = []
    if role:
        pills.append((f'role: {role}', 'blue', 'crust'))
    if identity in ('work', 'personal'):
        pills.append((identity, 'teal', 'crust'))
    pills.append(('macOS' if sys.platform == 'darwin' else 'Linux', 'surface0', 'subtext0'))
    if preview:
        pills.append(('preview', 'yellow', 'crust'))
    return pills


def main():
    home = Path(pwd.getpwuid(os.getuid()).pw_dir).resolve()
    limit = resource.getrlimit(resource.RLIMIT_NOFILE)[0]
    os.closerange(3, limit if limit != resource.RLIM_INFINITY else os.sysconf('SC_OPEN_MAX'))
    check_output_descriptors(home)
    if os.getuid() == 0 or os.getuid() != os.geteuid() or os.getgid() != os.getegid():
        raise ValueError('Run home setup as your own unprivileged user')
    command, *args = sys.argv[1:]
    verbose = os.environ.get('DOTFILES_VERBOSE') == '1' or any(a in ('--verbose', '-v') for a in args)
    worker_args = [a for a in args if a not in ('--verbose', '-v')]
    preview = '--preview' in worker_args or any(a in ('--help', '-h') for a in worker_args)
    if '--help' in worker_args or '-h' in worker_args:
        print(f'Usage: ./{command} [--preview] [--verbose] [--forget-answers] [--yes]')
        if command == 'install':
            print('  [--role personal-arch|mac-work|headless-ssh|cyber-study-lab|kali-study|default]')
            print('  [--change-profile] [--identity work|personal] [--change-identity]')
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

    ui = create_ui()
    files = HomeFiles(home)
    env = environment(home)
    env['DOTFILES_HOME_CHECKOUT'] = str(ROOT)
    env['DOTFILES_COMMAND'] = command
    env['DOTFILES_HOME_PLAN_VERSION'] = '1'
    env['DOTFILES_UI'] = ui.style
    if verbose:
        env['DOTFILES_VERBOSE'] = '1'
    interactive = (sys.stdin.isatty() and not preview and command == 'install'
                   and not any(a in ('--yes', '-y') for a in worker_args)
                   and not any(env.get(k) == '1' for k in ('DOTFILES_YES', 'DOTFILES_NONINTERACTIVE')))
    grouped_review = interactive and hasattr(ui, 'review_row')

    t_start = time.monotonic()
    warnings = 0
    with contextlib.ExitStack() as stack:
        stack.callback(os.close, files.fd)
        files.check_home_mount()
        fcntl.flock(files.fd, fcntl.LOCK_EX)
        # Inspect the checkout and config parents against the account's mount.
        with files.parent(ROOT / 'install'):
            pass
        conf_state = files.state(config / 'dotfiles/machine.conf')
        ui.banner(
            'dotfiles',
            title=f'home {command}',
            accent='mauve',
            pills=_banner_pills(conf_state, worker_args, preview),
        )
        ensure_linux_sandbox(interactive)

        def scratch():
            return Path(stack.enter_context(tempfile.TemporaryDirectory(dir=home)))
        changes = Changes(files)
        updating = command == 'update' and not preview
        if updating:
            ui.phase('Checking for updates', color='blue')
        public = fast_forward(ROOT, changes, scratch(), env, ui=ui) if updating else Checkout(ROOT, ROOT)
        source = public.source
        plan_env = dict(env)

        while True:
            if interactive:
                changes = Changes(files)
            raw = worker(['bash', str(source / 'lib/install-home.sh'), *worker_args], plan_env, source,
                         step='Reading installer choices', interactive=interactive)
            plan = read_home_plan(raw, preview, '--forget-answers' in worker_args)
            actions = plan.actions.split()
            private_active = 'private_hook' in actions
            if not grouped_review:
                ui.plan(plan, private_active=private_active)
            private = None
            if private_active:
                private = private_checkout(changes, scratch, env, updating, ui=ui)
            configure(changes, config / 'dotfiles/machine.conf', plan.role, plan.identity, plan.choices.split())
            shell_config(changes, plan.shell, plan.activate == '1')
            links(changes, config, plan.groups.split(), source)
            if 'agents' in actions:
                agent_links(changes, config)
            secure_localrc(changes, source)
            if plan.reset == '1':
                changes.add(Path(env.get('DOTFILES_ANSWERS_FILE', ROOT / 'cache/install-answers')), None)
            if grouped_review:
                answer = review_home(ui, changes, config, plan, private, verbose=verbose)
            else:
                changes.report(ui=ui, verbose=verbose)
                if preview:
                    return
                if not interactive:
                    break
                answer = ui.confirm_apply(allow_back=True).strip().lower()
            if answer in ('y', 'yes'):
                break
            if answer in ('b', 'back', 'e', 'edit'):
                plan_env = dict(
                    env,
                    DOTFILES_WIZARD_RESUME='1',
                    DOTFILES_SEED_ROLE=plan.role,
                    DOTFILES_SEED_IDENTITY=plan.identity,
                    DOTFILES_SEED_CHOICES=plan.choices,
                    DOTFILES_START_STEP='3',
                )
                continue
            if ui.style == 'plain':
                ui.info('Setup skipped. No changes applied.')
            else:
                ui.footer('Setup skipped. No changes applied.', ok=False)
            return

        warnings += sum(
            1 for line in plan.description.splitlines()
            if line.strip().startswith('Shell setup needs ')
        )
        ui.phase('Applying & hooks', color='lavender', rail_color='lavender')
        if 'git' in actions:
            t0 = time.monotonic()
            if ui.style == 'plain':
                ui.step('Preparing your Git aliases and defaults...')
            stage_git_settings(changes, scratch(), env, source, interactive)
            if ui.style != 'plain':
                ui.step('Staged Git aliases and defaults', elapsed_ms=(time.monotonic() - t0) * 1000, status='ok')
        if 'ssh_key' in actions:
            ssh_key(changes, scratch(), env, ui=ui)
        if 'private_hook' in actions:
            t0 = time.monotonic()
            ran_hook = optional_hook(changes, scratch(), command, env, public, private, ui=ui)
            if not ran_hook:
                warnings += 1
            elif ui.style != 'plain':
                rel_priv = f'~/{private.path.relative_to(home)}'
                ui.step(
                    f'Ran private {command} hook ({rel_priv})',
                    elapsed_ms=(time.monotonic() - t0) * 1000,
                    status='ok',
                )

        created = sum(1 for old, new in changes.entries.values() if old is None and new is not None)
        modified = sum(1 for old, new in changes.entries.values() if old is not None and new is not None)
        removed = sum(1 for _, new in changes.entries.values() if new is None)
        changed = bool(changes.entries)
        if changed:
            t0 = time.monotonic()
            if ui.style == 'plain':
                ui.step('Applying changes to your home directory...')
            changes.apply()
            if ui.style != 'plain':
                count_now = created + modified + removed
                noun = 'change' if count_now == 1 else 'changes'
                ui.step(
                    f'Applied {count_now} {noun} to $HOME',
                    elapsed_ms=(time.monotonic() - t0) * 1000,
                    status='ok',
                )
        else:
            changes.apply()
        if 'private_hook' in actions and 'agents' in actions:
            refreshed = Changes(files)
            agent_links(refreshed, config)
            if refreshed.entries:
                if ui.style == 'plain':
                    ui.step('Linking agent instructions and skills...')
                created += sum(1 for old, new in refreshed.entries.values() if old is None and new is not None)
                modified += sum(1 for old, new in refreshed.entries.values() if old is not None and new is not None)
                removed += sum(1 for _, new in refreshed.entries.values() if new is None)
                changed = True
                refreshed.apply()
                if ui.style != 'plain':
                    ui.step('Linked agent instructions and skills', status='ok')
            else:
                refreshed.apply()

    total_applied = created + modified + removed
    if ui.style == 'plain':
        result = 'Home update complete.' if updating else 'Home setup complete.'
        if not changed:
            result += ' Everything was already up to date.'
    else:
        result = 'Home update complete' if updating else 'Home setup complete'
    summary_pills = []
    if total_applied:
        summary_pills.append((f'{total_applied} applied', 'green', 'crust'))
    else:
        summary_pills.append(('up to date', 'surface0', 'subtext0'))
    if private_active:
        summary_pills.append(('+private', 'lavender', 'crust'))
    if warnings:
        summary_pills.append((f'{warnings} warning' if warnings == 1 else f'{warnings} warnings', 'yellow', 'crust'))
    ui.footer(result, pills=summary_pills, elapsed_s=time.monotonic() - t_start, ok=True)


if __name__ == '__main__':
    try:
        main()
    except (KeyboardInterrupt, EOFError):
        create_ui().cancelled('Home setup cancelled.')
        sys.exit(130)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(create_ui().stopped(f'Home setup stopped: {error}'))
