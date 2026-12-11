"""Describe the selected profile before the optional actions are chosen."""
import argparse
from collections import defaultdict
import os
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from home_setup import Changes, HomeFiles, ROOT, links, secure_localrc, shell_config


def quantity(count, singular):
    return f'{count} {singular}{"s" if count != 1 else ""}'


def group_status(entries, unchanged):
    if not entries:
        return 'Up to date' if unchanged else 'No managed files'
    if all(old is None and new is not None and new[0] == 'link' for old, new in entries):
        return quantity(len(entries), 'file') + ' to link'
    return quantity(len(entries), 'file change')


def profile_rows(home, checkout, config, args):
    startup = home / '.zshrc'
    terminal_groups = [g for g in ('nvim', 'tmux', 'atuin', 'themes') if g in args.groups]
    groups = terminal_groups + [g for g in args.groups if g not in terminal_groups]
    names = {'nvim': 'Neovim', 'themes': 'Themes', 'atuin': 'Atuin'}
    changes = None
    by_group = defaultdict(list)
    kept = set()
    if checkout.is_relative_to(home):
        files = HomeFiles(home)
        try:
            changes = Changes(files)
            shell_config(changes, args.shell, not args.missing, checkout=checkout)
            links(changes, config, groups, checkout, checkout=checkout)
            secure_localrc(changes, checkout)
        finally:
            os.close(files.fd)
        for path, entry in changes.entries.items():
            if path != startup and path.is_relative_to(config):
                by_group[path.relative_to(config).parts[0]].append(entry)
        kept = {p.relative_to(config).parts[0] for p in changes.unchanged if p.is_relative_to(config)}
        yield 'Summary', quantity(len(changes.entries), 'profile file change')

    yield 'Starship', f'Installed at {args.starship}' if args.starship else 'Executable missing'
    if args.missing:
        remove_loader = changes and startup in changes.entries
        activation = 'Remove the managed startup line' if remove_loader else 'Skip activation'
        yield 'Zsh startup', f'{activation} · missing {", ".join(args.missing.split())}'
    elif changes is None:
        # A standalone worker can be exercised outside a home checkout.
        yield 'Zsh startup', '~/.zshrc loads the selected profile on new sessions'
    elif startup in changes.entries:
        yield 'Zsh startup', 'Will enable in ~/.zshrc for new Zsh sessions'
    else:
        yield 'Zsh startup', 'Already configured in ~/.zshrc'
    prompt_config = checkout / 'zsh/starship/starship.toml'
    display = f'~/{prompt_config.relative_to(home)}' if checkout.is_relative_to(home) else str(prompt_config)
    yield 'Prompt config', display if prompt_config.is_file() else f'{display} (missing)'

    for group in groups + sorted(by_group.keys() - set(groups)):
        if changes is None:
            status = f'{config / group}'
        else:
            status = group_status(by_group[group], group in kept)
        if group == 'tmux':
            status += ' · ' + ('manual startup' if args.tmux == 'manual' else args.tmux)
        yield names.get(group, group), status
    if 'tmux' not in groups:
        yield 'tmux', args.tmux
    yield 'Local settings', 'Only your account can access ~/.localrc and its backups after setup'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for option in ('shell', 'starship', 'missing', 'tmux'):
        parser.add_argument('--' + option, required=True)
    parser.add_argument('--groups', nargs='*', required=True)
    args = parser.parse_args()
    home = Path.home()
    checkout = Path(os.environ.get('DOTFILES_HOME_CHECKOUT', ROOT))
    config = Path(os.environ.get('XDG_CONFIG_HOME') or home / '.config')
    try:
        rows = list(profile_rows(home, checkout, config, args))
    except (ValueError, OSError) as exc:
        # Let the user go back and change profiles if one cannot be planned.
        # The publisher will independently check the final selection.
        rows = [('Review needed', str(exc))]
    for key, value in rows:
        print(key, ''.join(c if c.isprintable() else repr(c)[1:-1] for c in value), sep='\t')


if __name__ == '__main__':
    main()
