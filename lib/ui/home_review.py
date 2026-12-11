"""Review the file changes already planned by the home installer."""
from collections import Counter, defaultdict
from collections.abc import Mapping
import os


def show_managed_paths(ui, home, paths):
    # Older renderer callers can supply just the path names.
    kinds = paths if isinstance(paths, Mapping) else {}
    for path in sorted(paths or ()):
        status = 'Already linked' if kinds.get(path) == 'link' else 'Up to date'
        ui.review_row(f'~/{path.relative_to(home)}', status)


def ssh_key_review(files):
    """Inspect names through the same home parent without reading the user's key."""
    key = files.home / '.ssh/id_ed25519'
    try:
        with files.parent(key) as (fd, name):
            present = len({name, name + '.pub'}.intersection(os.listdir(fd)))
    except FileNotFoundError:
        present = 0
    except (OSError, ValueError):
        return 'Check the SSH key paths after approval', True
    if present == 2:
        return 'Keep the existing ~/.ssh/id_ed25519 key pair', False
    if present == 1:
        return 'Incomplete key pair — restore the missing file or edit choices', True
    return 'Generate ~/.ssh/id_ed25519 after approval', True


def review_home(ui, changes, config, plan, private, *, verbose=False):
    home = changes.files.home
    counts = defaultdict(Counter)
    for path, (old, new) in changes.entries.items():
        group = path
        if path.is_relative_to(config):
            parts = path.relative_to(config).parts
            if parts:
                group = config / parts[0]
        if new is None:
            action = 'removal'
        elif path.name.endswith('.backup.dotfiles'):
            action = 'backup'
        elif new[0] == 'link':
            action = 'new link' if old is None else 'replacement link'
        elif old is None:
            action = 'new path'
        else:
            action = 'change'
        counts[group][action] += 1

    count = len(changes.entries)
    noun = 'file change' if count == 1 else 'file changes'
    heading = f'{count} planned {noun}'
    if ui.style == 'plain':
        ui.info(f'Review changes — {heading}')
    else:
        ui.phase('Review changes', color='blue', detail=heading)
    for group in sorted(counts, key=lambda group: (group != home / '.zshrc', group)):
        operations = counts[group]
        summary = ', '.join(f'{n} {action}{"" if n == 1 else "s"}' for action, n in operations.items())
        if group == home / '.zshrc' and plan.activate == '1':
            summary = f'Load {plan.role} in new Zsh sessions'
        ui.review_row(f'~/{group.relative_to(home)}', summary)
    if plan.activate == '0':
        for line in plan.description.splitlines():
            if line.strip().startswith('Shell setup needs '):
                ui.warn(line.strip())
    show_managed_paths(ui, home, changes.unchanged)

    actions = plan.actions.split()
    pending_actions = False
    if 'git' in actions:
        ui.review_row('Git settings', 'Apply aliases and defaults after approval')
        pending_actions = True
    if 'ssh_key' in actions:
        status, pending = ssh_key_review(changes.files)
        ui.review_row('SSH key', status)
        pending_actions |= pending
    if 'private_hook' in actions:
        hook = private.source / 'install'
        if os.access(hook, os.X_OK):
            ui.review_row('Private hook', f'Run ~/{private.path.relative_to(home)}/install after approval')
            pending_actions = True
        else:
            ui.review_row('Private hook', 'Skip · no executable private installer')

    if count:
        apply_label = f'Apply {count} {noun}'
    elif pending_actions:
        apply_label = 'Run selected actions'
    else:
        apply_label = 'Finish setup'

    files_shown = verbose or not count
    if verbose and count:
        ui.changes(changes.entries, home, verbose=True)
    while True:
        answer = ui.confirm_apply(apply_label=apply_label, allow_details=not files_shown).strip().lower()
        if answer not in ('d', 'details'):
            return answer
        if not files_shown:
            ui.changes(changes.entries, home, verbose=True)
            files_shown = True
