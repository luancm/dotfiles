"""Unit and PTY tests for lib/ui/, profiles, and back-navigable wizards."""
from __future__ import annotations

import errno
import io
import os
from pathlib import Path
import pty
import select
import signal
import subprocess
import sys
import tempfile
import termios
import time
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'lib'))

import home_setup
from home_files import Changes, HomeFiles
from ui import create_ui, select_style
from ui.palette import MOCHA_FALLBACK, Palette, load_palette_env, supports_truecolor


def _has_home_sandbox() -> bool:
    if sys.platform == 'darwin':
        return os.access('/usr/bin/sandbox-exec', os.X_OK)
    if sys.platform.startswith('linux'):
        return os.access('/usr/bin/bwrap', os.X_OK) or os.access('/tools/bwrap', os.X_OK)
    return False


class FakeStream(io.StringIO):
    def __init__(self, tty: bool) -> None:
        super().__init__()
        self._tty = tty

    def isatty(self) -> bool:
        return self._tty


def run_pty(
    argv,
    steps,
    *,
    env=None,
    cwd=None,
    capture_stdout_pipe=False,
    timeout=15.0,
):
    """Drive an interactive CLI over a PTY and return (exit_code, pty_output, stdout_bytes)."""
    if capture_stdout_pipe:
        out_r, out_w = os.pipe()
    else:
        out_r = out_w = None

    pid, master = pty.fork()
    if pid == 0:
        try:
            if capture_stdout_pipe:
                os.dup2(out_w, 1)
                os.close(out_r)
                os.close(out_w)
            if cwd:
                os.chdir(cwd)
            if env is not None:
                os.execvpe(argv[0], argv, env)
            os.execvp(argv[0], argv)
        except BaseException:
            os._exit(127)

    if capture_stdout_pipe:
        os.close(out_w)

    transcript = bytearray()
    stdout_buf = bytearray()
    pending = list(steps)
    pos = 0
    status = None
    deadline = time.monotonic() + timeout
    watch = [master] + ([out_r] if capture_stdout_pipe else [])

    try:
        while time.monotonic() < deadline:
            if status is None:
                exited, res = os.waitpid(pid, os.WNOHANG)
                if exited:
                    status = res
            if not watch:
                if status is not None:
                    break
                time.sleep(0.02)
                continue
            readable, _, _ = select.select(watch, [], [], 0 if status is not None else 0.05)
            for fd in readable:
                try:
                    chunk = os.read(fd, 4096)
                except OSError as err:
                    if err.errno != errno.EIO:
                        raise
                    chunk = b''
                if not chunk:
                    watch.remove(fd)
                    continue
                if fd == master:
                    transcript.extend(chunk)
                    while pending and pending[0][0] in transcript[pos:]:
                        needle, reply = pending.pop(0)
                        idx = transcript.find(needle, pos)
                        pos = idx + len(needle)
                        os.write(master, reply)
                else:
                    stdout_buf.extend(chunk)
            if status is not None and not readable:
                break
        else:
            waiting = pending[0][0] if pending else b'exit'
            raise AssertionError(
                f'Timed out waiting for {waiting!r}; transcript tail:\n'
                f'{transcript[-800:].decode(errors="replace")}'
            )
    finally:
        if status is None:
            os.kill(pid, signal.SIGKILL)
            _, status = os.waitpid(pid, 0)
        os.close(master)
        if out_r is not None:
            os.close(out_r)

    code = os.waitstatus_to_exitcode(status)
    return code, bytes(transcript), bytes(stdout_buf)


class PaletteAndRendererTests(unittest.TestCase):
    def test_palette_env_loads_all_mocha_keys(self):
        loaded = load_palette_env()
        self.assertEqual(loaded['flavor'], 'mocha')
        for key, expected in MOCHA_FALLBACK.items():
            self.assertEqual(loaded[key], expected, f'mismatch for {key}')

    def test_renderer_selection_rules(self):
        tty = FakeStream(True)
        pipe = FakeStream(False)
        self.assertEqual(select_style(stream=tty, env={'TERM': 'xterm-256color'}), 'pills')
        self.assertEqual(select_style(stream=pipe, env={'TERM': 'xterm-256color'}), 'plain')
        self.assertEqual(select_style(stream=tty, env={'NO_COLOR': '1', 'DOTFILES_UI': 'pills'}), 'plain')
        self.assertEqual(select_style(stream=tty, env={'DOTFILES_UI': 'plain'}), 'plain')
        self.assertEqual(select_style(stream=pipe, env={'DOTFILES_UI': 'pills'}), 'pills')
        self.assertEqual(select_style(stream=tty, env={'TERM': 'dumb'}), 'plain')

    def test_truecolor_vs_16color_and_no_color(self):
        self.assertTrue(supports_truecolor({'COLORTERM': 'truecolor'}))
        self.assertTrue(supports_truecolor({'TERM': 'xterm-ghostty'}))
        self.assertFalse(supports_truecolor({'TERM': 'xterm'}))

        p_tc = Palette(color_enabled=True, truecolor=True, powerline=True)
        self.assertIn('\033[38;2;203;166;247m', p_tc.fg('mauve'))
        pill = p_tc.pill('λ dotfiles', 'mauve')
        self.assertIn('\ue0b6', pill)
        self.assertIn('\ue0b4', pill)

        p_16 = Palette(color_enabled=True, truecolor=False, powerline=False)
        self.assertEqual(p_16.fg('mauve'), '\033[95m')
        self.assertNotIn('\ue0b6', p_16.pill('λ dotfiles', 'mauve'))

        p_nc = Palette(color_enabled=False, truecolor=False, powerline=False)
        self.assertEqual(p_nc.paint('hello', fg='mauve', bold=True), 'hello')
        self.assertEqual(p_nc.pill('λ dotfiles', 'mauve'), '[λ dotfiles]')

    def test_plain_renderer_output_matches_ci_contract(self):
        out = FakeStream(False)
        err = FakeStream(False)
        ui = create_ui('plain', stream=out, err_stream=err, env={'NO_COLOR': '1'})
        self.assertEqual(ui.style, 'plain')
        ui.banner('dotfiles', pills=[('preview', 'yellow', 'crust')])
        plan = home_setup.HomePlan(
            'Machine role: default\nSystem packages: zsh starship',
            'default', 'work', 'zsh/zshrc.symlink', '1', '1', '0',
            'git localrc', 'nvim', 'home_git=yes',
        )
        ui.plan(plan)
        home = Path('/tmp/fake-home')
        ui.changes({home / '.zshrc': (None, ('file', 0o600, b''))}, home, unchanged_count=3)
        ui.footer('Home setup complete.')
        lines = out.getvalue().splitlines()
        self.assertEqual(lines, [
            '[ .. ] Machine role: default',
            '[ .. ] System packages: zsh starship',
            '[ .. ] Create ~/.zshrc',
            '[ OK ] Home setup complete.',
        ])

    def test_pills_renderer_features(self):
        out = FakeStream(True)
        err = FakeStream(True)
        ui = create_ui(
            'pills',
            stream=out,
            err_stream=err,
            env={'COLORTERM': 'truecolor', 'LANG': 'en_US.UTF-8', 'COLUMNS': '80'},
        )
        self.assertEqual(ui.style, 'pills')
        ui.banner(
            'dotfiles',
            title='home install',
            pills=[
                ('role: mac-work', 'blue', 'crust'),
                ('work', 'teal', 'crust'),
                ('macOS', 'surface0', 'subtext0'),
            ],
        )
        plan = home_setup.HomePlan(
            'Machine role: mac-work\ntmux startup: manual\nHome settings for install and update:\n  yes  Apply dotfiles aliases',
            'mac-work', 'work', 'zsh/profiles/mac-work.zsh', '1', '0', '0',
            'git localrc private_hook', 'atuin ghostty mise nvim themes',
            'home_git=yes home_private_hook=yes home_ssh_key=no',
        )
        ui.plan(plan, private_active=True)
        home = Path('/tmp/fake-home')
        ui.changes(
            {
                home / '.zshrc': (None, ('file', 0o600, b'')),
                home / '.gitconfig': (('file', 0o600, b'a'), ('file', 0o600, b'b')),
                home / '.old': (('file', 0o600, b'a'), None),
            },
            home,
        )
        ui.footer(
            'Home setup complete',
            pills=[('3 applied', 'green', 'crust'), ('+private', 'lavender', 'crust')],
            elapsed_s=0.42,
        )
        rendered = out.getvalue()
        self.assertIn('λ dotfiles', rendered)
        self.assertIn('home install', rendered)
        self.assertIn('role: mac-work', rendered)
        self.assertIn('macOS', rendered)
        self.assertIn('─' * 40, rendered)
        self.assertIn('Home plan', rendered)
        self.assertIn('writes confined to $HOME', rendered)
        self.assertIn('zsh/profiles/mac-work.zsh', rendered)
        self.assertIn('(tmux: manual)', rendered)
        self.assertIn('ssh_key (off)', rendered)
        self.assertIn('Planned changes', rendered)
        self.assertIn('1 create · 1 change · 1 remove', rendered)
        self.assertIn('+ Create', rendered)
        self.assertIn('~ Change', rendered)
        self.assertIn('- Remove', rendered)
        self.assertIn('3 applied', rendered)
        self.assertIn('+private', rendered)
        self.assertIn('in 0.42s', rendered)

    def test_unknown_renderer_falls_back_to_plain(self):
        out = FakeStream(False)
        ui = create_ui('nonexistent_style', stream=out, env={})
        self.assertEqual(ui.style, 'plain')

    def test_managed_paths_are_visible_and_labeled_once(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp).resolve()
            settings = home / '.localrc'
            settings.write_text('# settings\n', encoding='utf-8')
            linked = home / '.config' / 'atuin' / 'config.toml'
            linked.parent.mkdir(parents=True)
            linked.symlink_to(settings)
            files = HomeFiles(home)
            self.addCleanup(os.close, files.fd)
            changes = Changes(files)
            for path in (linked, settings):
                changes.add(path, files.state(path))
            changes.add(home / '.pending', ('file', 0o600, b'new'))
            plan = home_setup.HomePlan('', 'kali-study', 'personal', 'zsh/profiles/kali-study.zsh',
                                       '1', '0', '0', '', 'atuin', '')

            for style in ('plain', 'pills'):
                for mode in ('report', 'show files', 'verbose'):
                    with self.subTest(style=style, mode=mode):
                        out = FakeStream(False)
                        ui = create_ui(style, stream=out, env={'TERM': 'xterm-256color'})
                        if mode == 'report':
                            changes.report(ui=ui)
                        else:
                            answers = ['d', 'n'] if mode == 'show files' else ['n']
                            with patch('builtins.input', side_effect=answers):
                                home_setup.review_home(ui, changes, home / '.config', plan, None,
                                                       verbose=(mode == 'verbose'))
                            self.assertIn('1 planned file change', out.getvalue())
                            self.assertIn('Apply 1 file change', out.getvalue())
                        rendered = out.getvalue()
                        before_prompt = rendered.split('Apply 1 file change', 1)[0]
                        for label, status in (('~/.config/atuin/config.toml', 'Already linked'),
                                              ('~/.localrc', 'Up to date')):
                            rows = [line for line in rendered.splitlines() if label in line]
                            self.assertEqual(len(rows), 1, (label, rows))
                            self.assertIn(rows[0], before_prompt)
                            self.assertIn(status, rows[0])


class ShellConfigProfileTests(unittest.TestCase):
    def test_opening_preview_matches_the_shell_and_link_plan_without_writing(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp).resolve()
            checkout = home / '.dotfiles'
            config = home / 'xdg'
            source = checkout / '.config/nvim/init.lua'
            source.parent.mkdir(parents=True)
            source.touch()
            toml = checkout / 'zsh/starship/starship.toml'
            toml.parent.mkdir(parents=True)
            toml.touch()
            (checkout / '.localrc.example').write_bytes(b'# personal settings\n')
            shell = 'zsh/profiles/kali-study.zsh'

            def preview(missing=''):
                out = subprocess.check_output(
                    [sys.executable, '-IB', str(ROOT / 'lib/home_preview.py'),
                     '--shell', shell, '--starship', '' if missing else '/usr/bin/starship',
                     '--missing', missing, '--tmux', 'manual', '--groups', 'nvim'],
                    env={**os.environ, 'HOME': str(home), 'XDG_CONFIG_HOME': str(config),
                         'DOTFILES_HOME_CHECKOUT': str(checkout)}, text=True,
                )
                return dict(line.split('\t', 1) for line in out.splitlines())

            initial = preview()
            self.assertEqual(initial['Summary'], '3 profile file changes')
            self.assertEqual(initial['Starship'], 'Installed at /usr/bin/starship')
            self.assertIn('Will enable', initial['Zsh startup'])
            self.assertEqual(initial['Prompt config'], '~/.dotfiles/zsh/starship/starship.toml')
            self.assertEqual(initial['Neovim'], '1 file to link')
            self.assertEqual(list(home.iterdir()), [checkout])

            files = HomeFiles(home)
            try:
                changes = Changes(files)
                home_setup.shell_config(changes, shell, True, checkout=checkout)
                home_setup.links(changes, config, ['nvim'], checkout, checkout=checkout)
                home_setup.secure_localrc(changes, checkout)
                changes.apply()
            finally:
                os.close(files.fd)
            current = preview()
            self.assertEqual(current['Summary'], '0 profile file changes')
            self.assertIn('Already configured', current['Zsh startup'])
            self.assertEqual(current['Neovim'], 'Up to date')
            self.assertIn('~/.localrc', current['Local settings'])
            skipped = preview('starship')
            self.assertEqual(skipped['Summary'], '1 profile file change')
            self.assertIn('missing starship', skipped['Zsh startup'])
            self.assertIn(shell, (home / '.zshrc').read_text())

    def test_shell_config_supports_headless_ssh_profile(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp).resolve()
            (home / '.zshrc').write_text('export KEEP_ME=1\n', encoding='utf-8')
            fake_root = home / '.dotfiles'
            fake_root.mkdir()
            files = HomeFiles(home)
            try:
                changes = Changes(files)
                with patch.object(home_setup, 'ROOT', fake_root):
                    home_setup.shell_config(changes, 'zsh/profiles/headless-ssh.zsh', True)
                changes.apply()
                content = (home / '.zshrc').read_text(encoding='utf-8')
                self.assertIn('export KEEP_ME=1\n', content)
                self.assertIn('zsh/profiles/headless-ssh.zsh', content)
                self.assertTrue(content.startswith('export KEEP_ME=1\n'))
            finally:
                os.close(files.fd)

    def test_shell_config_supports_mac_work_profile_and_disables_auto_tmux(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp).resolve()
            (home / '.zshrc').write_text('export KEEP_ME=1\n', encoding='utf-8')
            fake_root = home / '.dotfiles'
            fake_root.mkdir()
            files = HomeFiles(home)
            try:
                changes = Changes(files)
                with patch.object(home_setup, 'ROOT', fake_root):
                    home_setup.shell_config(changes, 'zsh/profiles/mac-work.zsh', True)
                changes.apply()
                content = (home / '.zshrc').read_text(encoding='utf-8')
                self.assertIn('export KEEP_ME=1\n', content)
                self.assertIn('zsh/profiles/mac-work.zsh', content)
                self.assertTrue(content.startswith('# Managed by dotfiles: shell startup\n'))
            finally:
                os.close(files.fd)

            # Sourcing zsh/profiles/mac-work.zsh must set NO_AUTO_TMUX=1 while
            # sourcing zsh/zshrc.symlink and restore the previous state afterward.
            stub_root = Path(tmp).resolve() / 'stub-dotfiles'
            (stub_root / 'zsh' / 'profiles').mkdir(parents=True)
            (stub_root / 'zsh' / 'profiles' / 'mac-work.zsh').write_text(
                (ROOT / 'zsh/profiles/mac-work.zsh').read_text(encoding='utf-8'),
                encoding='utf-8',
            )
            (stub_root / 'zsh' / 'zshrc.symlink').write_text(
                'print -r -- "INSIDE=${NO_AUTO_TMUX:-unset}"\n',
                encoding='utf-8',
            )
            res = subprocess.run(
                [
                    'zsh', '-fc',
                    f'unset NO_AUTO_TMUX; source {str(stub_root / "zsh/profiles/mac-work.zsh")!r}; '
                    'print -r -- "AFTER=${NO_AUTO_TMUX:-unset}"',
                ],
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.stdout.splitlines(), ['INSIDE=1', 'AFTER=unset'])


class InstallWizardPtyTests(unittest.TestCase):
    def _role_order(self, seed: str = '') -> list[str]:
        res = subprocess.run(
            ['bash', '-c', 'source "$DOTFILES/lib/machine_role.sh"; machine_role_choices "$1"', '_', seed],
            check=True,
            capture_output=True,
            text=True,
            env={**os.environ, 'DOTFILES': str(ROOT)},
        )
        return [line.strip() for line in res.stdout.splitlines() if line.strip()]

    def _clean_env(self, home: Path, extra=None):
        env = {
            'HOME': str(home),
            'PATH': os.environ.get('PATH', '/usr/bin:/bin'),
            'TERM': 'xterm-256color',
            'COLORTERM': 'truecolor',
            'LANG': 'en_US.UTF-8',
            'DOTFILES_COMMAND': 'install',
            'DOTFILES_HOME_PLAN_VERSION': '1',
            'DOTFILES_UI': 'pills',
        }
        if extra:
            env.update(extra)
        return env

    def test_bash_palette_auto_detects_pills_on_tty_without_dotfiles_ui(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp).resolve()
            env = self._clean_env(home)
            env.pop('DOTFILES_UI', None)
            env['DOTFILES'] = str(ROOT)
            code, transcript, _ = run_pty(
                [
                    'bash', '-c',
                    'source "$DOTFILES/lib/io_handlers.sh"; '
                    'printf "STYLE=%s RAW=%d\\n" "$UI_STYLE" "$(ui_can_use_raw_keys && echo 1 || echo 0)"',
                ],
                [],
                env=env,
            )
            self.assertEqual(code, 0, transcript.decode(errors='replace'))
            self.assertIn(b'STYLE=pills RAW=1', transcript)

    def test_install_home_arrow_keys_back_navigation_and_space_checklist(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp).resolve()
            # Fresh install picks cyber-study-lab via Up arrow; backing out of
            # Identity preserves cyber-study-lab at index 0, so compute the
            # exact Down count to headless-ssh for this platform's role order.
            revisit_order = self._role_order('cyber-study-lab')
            self.assertEqual(revisit_order[0], 'cyber-study-lab')
            headless_downs = revisit_order.index('headless-ssh')
            steps = [
                # Step 1 -> Up arrow wraps to cyber-study-lab + Enter
                (b'Which machine profile?', b'\x1b[A\r'),
                # Step 2 -> Left arrow goes back to Step 1
                (b'Which identity should integrations use?', b'\x1b[D'),
                # Step 1 -> Move to headless-ssh in actual platform order + Enter
                (b'Which machine profile?', (b'\x1b[B' * headless_downs) + b'\r'),
                # Step 2 -> Down, Down (unknown -> work -> personal) + Enter
                (b'Which identity should integrations use?', b'\x1b[B\x1b[B\r'),
                # Step 3 -> press b to step back to Step 2
                (b'Space toggle', b'b'),
                # Step 2 -> Enter keeps personal
                (b'Which identity should integrations use?', b'\r'),
                # Uncheck Git and check the next option, the private hook.
                (b'Space toggle', b' j \r'),
            ]
            code, transcript, stdout_raw = run_pty(
                ['bash', str(ROOT / 'lib/install-home.sh')],
                steps,
                env=self._clean_env(home),
                capture_stdout_pipe=True,
            )
            self.assertEqual(code, 0, transcript.decode(errors='replace'))
            # Stdout MUST parse strictly as a v1 plan record (zero UI leakage).
            plan = home_setup.read_home_plan(stdout_raw, preview=False, reset=False)
            self.assertEqual(plan.role, 'headless-ssh')
            self.assertEqual(plan.identity, 'personal')
            self.assertEqual(plan.shell, 'zsh/profiles/headless-ssh.zsh')
            self.assertEqual(plan.groups, 'atuin nvim themes tmux')
            self.assertIn('localrc', plan.actions.split())
            self.assertNotIn('home_localrc=', plan.choices)
            self.assertIn('private_hook', plan.actions.split())
            self.assertNotIn('git', plan.actions.split())
            self.assertNotIn('ssh_key', plan.actions.split())
            # Collapsed summary lines rendered on stderr & cursor restored.
            self.assertIn(b'Profile:', transcript)
            self.assertIn(b'Identity:', transcript)
            self.assertLess(transcript.index(b'Included with headless-ssh'),
                            transcript.index('Enter → Review changes'.encode()))
            self.assertIn(b'Optional actions:', transcript)
            self.assertIn(b'1 selected', transcript)
            self.assertNotIn(b'private_hook', transcript)
            self.assertIn(b'\x1b[?25h', transcript)
            # Zero writes to HOME by lib/install-home.sh.
            self.assertEqual(list(home.iterdir()), [])

    def test_install_home_back_from_identity_preserves_profile_choice(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp).resolve()
            steps = [
                # Step 1 -> Up arrow wraps to cyber-study-lab + Enter
                (b'Which machine profile?', b'\x1b[A\r'),
                # Step 2 -> Left arrow goes back to Step 1
                (b'Which identity should integrations use?', b'\x1b[D'),
                # Step 1 -> Enter immediately keeps cyber-study-lab (not index 0 default)
                (b'Which machine profile?', b'\r'),
                # Step 2 -> Enter keeps unknown
                (b'Which identity should integrations use?', b'\r'),
                # Step 3 -> Enter confirms defaults
                (b'Space toggle', b'\r'),
            ]
            code, transcript, stdout_raw = run_pty(
                ['bash', str(ROOT / 'lib/install-home.sh')],
                steps,
                env=self._clean_env(home),
                capture_stdout_pipe=True,
            )
            self.assertEqual(code, 0, transcript.decode(errors='replace'))
            plan = home_setup.read_home_plan(stdout_raw, preview=False, reset=False)
            self.assertEqual(plan.role, 'cyber-study-lab')
            self.assertEqual(plan.identity, 'unknown')
            self.assertEqual(list(home.iterdir()), [])

    @unittest.skipUnless(_has_home_sandbox(), 'requires sandbox-exec (macOS) or bwrap (Linux)')
    def test_install_home_inside_home_worker_sandbox_pty(self):
        """Verify stty + read -rn1 work inside macOS sandbox-exec / Linux bwrap over a real PTY."""
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp).resolve()
            runner = (
                f'import os, sys; sys.path.insert(0, {str(ROOT / "lib")!r}); '
                'from home_worker import worker; '
                f'out = worker(["bash", {str(ROOT / "lib/install-home.sh")!r}], '
                f'dict(os.environ), {str(ROOT)!r}, step="sandbox-pty-test", interactive=True); '
                'sys.stdout.buffer.write(out)'
            )
            steps = [
                # Step 1: Up wraps to cyber-study-lab + Enter
                (b'Which machine profile?', b'\x1b[A\r'),
                # Step 2: Down (work) + Enter
                (b'Which identity should integrations use?', b'\x1b[B\r'),
                # The private hook is the first of two optional actions on Kali.
                (b'Space toggle', b' \r'),
            ]
            code, transcript, stdout_raw = run_pty(
                [sys.executable, '-IB', '-c', runner],
                steps,
                env=self._clean_env(home),
                capture_stdout_pipe=True,
            )
            self.assertEqual(code, 0, transcript.decode(errors='replace'))
            plan = home_setup.read_home_plan(stdout_raw, preview=False, reset=False)
            self.assertEqual(plan.role, 'cyber-study-lab')
            self.assertEqual(plan.identity, 'work')
            self.assertIn('private_hook', plan.actions.split())
            self.assertIn('localrc', plan.actions.split())
            self.assertNotIn('ssh_key', plan.actions.split())
            self.assertNotIn('home_localrc=', plan.choices)
            self.assertEqual(list(home.iterdir()), [])

    def test_install_home_resume_from_preview_back(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp).resolve()
            env = self._clean_env(home, {
                'DOTFILES_WIZARD_RESUME': '1',
                'DOTFILES_SEED_ROLE': 'headless-ssh',
                'DOTFILES_SEED_IDENTITY': 'work',
                'DOTFILES_SEED_CHOICES': 'home_git=yes home_localrc=no home_private_hook=yes home_ssh_key=no',
                'DOTFILES_START_STEP': '3',
            })
            steps = [
                # Starts directly at Step 3 checklist; Left arrow returns to Step 2
                (b'Space toggle', b'\x1b[D'),
                # Step 2: Down (work -> personal) + Enter
                (b'Which identity should integrations use?', b'\x1b[B\r'),
                # Back at Step 3 -> Enter keeps seeded home actions (including private_hook)
                (b'Space toggle', b'\r'),
            ]
            code, transcript, stdout_raw = run_pty(
                ['bash', str(ROOT / 'lib/install-home.sh')],
                steps,
                env=env,
                capture_stdout_pipe=True,
            )
            self.assertEqual(code, 0, transcript.decode(errors='replace'))
            plan = home_setup.read_home_plan(stdout_raw, preview=False, reset=False)
            self.assertEqual(plan.role, 'headless-ssh')
            self.assertEqual(plan.identity, 'personal')
            self.assertIn('private_hook', plan.actions.split())
            self.assertIn('localrc', plan.actions.split())
            self.assertNotIn('home_localrc=', plan.choices)
            self.assertEqual(list(home.iterdir()), [])

    def test_install_home_plain_fallback_still_works(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp).resolve()
            steps = [
                (b'Which machine profile?', b'headless-ssh\n'),
                (b'Which identity should integrations use?', b'personal\n'),
                (b'Choose optional settings one by one?', b'n\n'),
            ]
            code, transcript, stdout_raw = run_pty(
                ['bash', str(ROOT / 'lib/install-home.sh')],
                steps,
                env=self._clean_env(home, {'DOTFILES_UI': 'plain'}),
                capture_stdout_pipe=True,
            )
            self.assertEqual(code, 0, transcript.decode(errors='replace'))
            self.assertNotIn(b'Let only me read and edit my shell settings file', transcript)
            plan = home_setup.read_home_plan(stdout_raw, preview=False, reset=False)
            self.assertNotIn('home_localrc=', plan.choices)
            self.assertEqual(plan.role, 'headless-ssh')
            self.assertEqual(plan.identity, 'personal')
            self.assertEqual(list(home.iterdir()), [])

    def test_install_home_profile_detail_card_updates_on_arrows_and_hides_default(self):
        """Fresh install hides `default` and updates the 3-line detail card live on ↑/↓."""
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp).resolve()
            # Fresh install list has 4 profiles (default hidden):
            # macOS: [mac-work, personal-arch, headless-ssh, cyber-study-lab]
            # Linux: [personal-arch, headless-ssh, mac-work, cyber-study-lab]
            # Down once moves from index 0 to index 1; Up wraps to cyber-study-lab;
            # then confirm cyber-study-lab -> identity work -> default actions.
            steps = [
                (b'Which machine profile?', b'\x1b[B'),
                (b'system   ', b'\x1b[A\x1b[A\r'),
                (b'Which identity should integrations use?', b'\x1b[B\r'),
                (b'Space toggle', b'\r'),
            ]
            code, transcript, stdout_raw = run_pty(
                ['bash', str(ROOT / 'lib/install-home.sh')],
                steps,
                env=self._clean_env(home),
                capture_stdout_pipe=True,
            )
            self.assertEqual(code, 0, transcript.decode(errors='replace'))
            plan = home_setup.read_home_plan(stdout_raw, preview=False, reset=False)
            self.assertEqual(plan.role, 'cyber-study-lab')
            # Rounded box + 3-line live detail card labels rendered and redrawn cleanly.
            self.assertIn('╭'.encode(), transcript)
            self.assertIn('╰'.encode(), transcript)
            self.assertIn('├'.encode(), transcript)
            self.assertIn(b'shell    ', transcript)
            self.assertIn(b'$HOME    ', transcript)
            self.assertIn(b'system   ', transcript)
            # Detail card updated to cyber-study-lab's system scope on arrow move.
            self.assertIn(b'terminal tools (nvim, rg, fd, fzf', transcript)
            # 4 items + 8 chrome/detail lines = 12 lines redrawn cleanly via CSI 12 A.
            self.assertIn(b'\x1b[12A', transcript)
            # `default` is hidden from fresh installs.
            self.assertNotIn(b'Classic OS-adaptive profile', transcript)

    def test_install_home_sticky_saved_role_and_identity_skip_steps_and_block_back(self):
        """Saved role and identity go directly to the profile overview and optional actions."""
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp).resolve()
            conf_dir = home / '.config/dotfiles'
            conf_dir.mkdir(parents=True)
            (conf_dir / 'machine.conf').write_text('profile=work\nrole=mac-work\n', encoding='utf-8')
            steps = [
                # With no prior step, Left and 'b' are ignored. Enter reviews the defaults.
                (b'Space toggle', b'\x1b[Db\r'),
            ]
            code, transcript, stdout_raw = run_pty(
                ['bash', str(ROOT / 'lib/install-home.sh')],
                steps,
                env=self._clean_env(home),
                capture_stdout_pipe=True,
            )
            self.assertEqual(code, 0, transcript.decode(errors='replace'))
            plan = home_setup.read_home_plan(stdout_raw, preview=False, reset=False)
            self.assertEqual(plan.role, 'mac-work')
            self.assertEqual(plan.identity, 'work')
            self.assertNotIn(b'Which machine profile?', transcript)
            self.assertNotIn(b'Which identity should integrations use?', transcript)
            self.assertIn(b'1. Optional actions', transcript)

            # Unclassified identity (profile=unknown) still prompts Step 2 while skipping saved Step 1.
            (conf_dir / 'machine.conf').write_text('profile=unknown\nrole=mac-work\n', encoding='utf-8')
            steps_unclassified = [
                # Starts directly at Identity; Left arrow & 'b' are ignored (no Step 1), Down picks work + Enter.
                (b'Which identity should integrations use?', b'\x1b[Db\x1b[B\r'),
                (b'Space toggle', b'\r'),
            ]
            code2, transcript2, stdout_raw2 = run_pty(
                ['bash', str(ROOT / 'lib/install-home.sh')],
                steps_unclassified,
                env=self._clean_env(home),
                capture_stdout_pipe=True,
            )
            self.assertEqual(code2, 0, transcript2.decode(errors='replace'))
            plan2 = home_setup.read_home_plan(stdout_raw2, preview=False, reset=False)
            self.assertEqual(plan2.role, 'mac-work')
            self.assertEqual(plan2.identity, 'work')
            self.assertNotIn(b'Which machine profile?', transcript2)
            self.assertIn(b'1. Identity', transcript2)
            self.assertIn(b'2. Optional actions', transcript2)

    def test_install_home_change_profile_and_change_identity_flags(self):
        """--change-profile/--change-identity re-open their respective steps; --role/--identity skip them."""
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp).resolve()
            conf_dir = home / '.config/dotfiles'
            conf_dir.mkdir(parents=True)
            (conf_dir / 'machine.conf').write_text('profile=personal\nrole=default\n', encoding='utf-8')

            # --change-profile re-opens Step 1 (surfacing saved `default` first) and skips saved Step 2.
            steps = [
                (b'Which machine profile?', b'\x1b[A\r'),
                (b'Space toggle', b'\r'),
            ]
            code, transcript, stdout_raw = run_pty(
                ['bash', str(ROOT / 'lib/install-home.sh'), '--change-profile'],
                steps,
                env=self._clean_env(home),
                capture_stdout_pipe=True,
            )
            self.assertEqual(code, 0, transcript.decode(errors='replace'))
            plan = home_setup.read_home_plan(stdout_raw, preview=False, reset=False)
            self.assertEqual(plan.role, 'cyber-study-lab')
            self.assertEqual(plan.identity, 'personal')
            self.assertIn(b'Which machine profile?', transcript)
            self.assertIn(b'Classic OS-adaptive profile', transcript)
            self.assertNotIn(b'Which identity should integrations use?', transcript)
            self.assertIn(b'1. Profile', transcript)
            self.assertIn(b'2. Optional actions', transcript)

            # --change-identity skips saved Step 1 and re-opens Step 2 (marking saved personal as current).
            steps_id = [
                (b'Which identity should integrations use?', b'\x1b[B\r'),
                (b'Space toggle', b'\r'),
            ]
            code_id, transcript_id, stdout_raw_id = run_pty(
                ['bash', str(ROOT / 'lib/install-home.sh'), '--change-identity'],
                steps_id,
                env=self._clean_env(home),
                capture_stdout_pipe=True,
            )
            self.assertEqual(code_id, 0, transcript_id.decode(errors='replace'))
            plan_id = home_setup.read_home_plan(stdout_raw_id, preview=False, reset=False)
            self.assertEqual(plan_id.role, 'default')
            self.assertEqual(plan_id.identity, 'work')
            self.assertNotIn(b'Which machine profile?', transcript_id)
            self.assertIn(b'Which identity should integrations use?', transcript_id)
            self.assertIn(b'(current)', transcript_id)

            # --role and --identity set values directly without prompting Steps 1 or 2.
            steps_flags = [
                (b'Space toggle', b'\r'),
            ]
            code2, transcript2, stdout_raw2 = run_pty(
                ['bash', str(ROOT / 'lib/install-home.sh'), '--role', 'headless-ssh', '--identity', 'work'],
                steps_flags,
                env=self._clean_env(home),
                capture_stdout_pipe=True,
            )
            self.assertEqual(code2, 0, transcript2.decode(errors='replace'))
            plan2 = home_setup.read_home_plan(stdout_raw2, preview=False, reset=False)
            self.assertEqual(plan2.role, 'headless-ssh')
            self.assertEqual(plan2.identity, 'work')
            self.assertNotIn(b'Which machine profile?', transcript2)
            self.assertNotIn(b'Which identity should integrations use?', transcript2)

            # update rejects --change-profile and --change-identity with the standard message.
            for flag in ('--change-profile', '--change-identity'):
                proc = subprocess.run(
                    ['bash', str(ROOT / 'lib/install-home.sh'), flag],
                    env=self._clean_env(home, {'DOTFILES_COMMAND': 'update'}),
                    capture_output=True,
                    text=True,
                )
                self.assertNotEqual(proc.returncode, 0)
                self.assertIn('Use ./install to change setup choices.', proc.stderr)

    def test_install_home_ctrl_c_and_eof_restore_tty_and_exit_130(self):
        for key in (b'\x03', b'\x04'):
            with tempfile.TemporaryDirectory() as tmp:
                home = Path(tmp).resolve()
                # Check ECHO & ICANON are restored after lib/install-home.sh exits.
                wrapper = (
                    f'bash {str(ROOT / "lib/install-home.sh")!r}; rc=$?; '
                    'python3 -IB -c "import termios; a=termios.tcgetattr(0)[3]; '
                    'print(\'TTY_OK\' if (a & termios.ECHO) and (a & termios.ICANON) else \'TTY_BAD\')" >&2; '
                    'exit $rc'
                )
                code, transcript, _ = run_pty(
                    ['bash', '-c', wrapper],
                    [(b'Which machine profile?', key)],
                    env=self._clean_env(home),
                    capture_stdout_pipe=True,
                )
                self.assertEqual(code, 130, transcript.decode(errors='replace'))
                self.assertIn(b'\x1b[?25h', transcript)
                self.assertIn(b'TTY_OK', transcript)
                self.assertEqual(list(home.iterdir()), [])


class PillsConfirmApplyPtyTests(unittest.TestCase):
    def _env(self):
        return {
            'PATH': os.environ.get('PATH', '/usr/bin:/bin'),
            'TERM': 'xterm-256color',
            'COLORTERM': 'truecolor',
            'LANG': 'en_US.UTF-8',
            'DOTFILES_UI': 'pills',
        }

    def test_confirm_apply_arrow_keys_shortcuts_and_cancel_restore_tty(self):
        cases = [
            # Default (Skip) on Enter
            (b'\r', 0, 'RESULT:n'),
            # Right arrow -> Apply to $HOME + Enter
            (b'\x1b[C\r', 0, 'RESULT:y'),
            # Right, Right -> ← Edit choices + Enter
            (b'\x1b[C\x1b[C\r', 0, 'RESULT:b'),
            # Vim l, l, h -> Apply to $HOME + Enter
            (b'llh\r', 0, 'RESULT:y'),
            # Instant single-key shortcuts
            (b'y', 0, 'RESULT:y'),
            (b'b', 0, 'RESULT:b'),
            (b'n', 0, 'RESULT:n'),
            # Ctrl+C and Ctrl+D -> exit 130 with TTY restored
            (b'\x03', 130, 'CANCELLED'),
            (b'\x04', 130, 'CANCELLED'),
        ]
        probe = (
            f'import sys, termios; sys.path.insert(0, {str(ROOT / "lib")!r}); '
            'from ui import create_ui; '
            'ui = create_ui("pills"); '
            'rc = 0\n'
            'try:\n'
            '    ans = ui.confirm_apply(allow_back=True)\n'
            '    print(f"RESULT:{ans}", flush=True)\n'
            'except (KeyboardInterrupt, EOFError):\n'
            '    print("CANCELLED", flush=True)\n'
            '    rc = 130\n'
            'a = termios.tcgetattr(0)[3]\n'
            'print("TTY_OK" if (a & termios.ECHO) and (a & termios.ICANON) else "TTY_BAD", flush=True)\n'
            'sys.exit(rc)\n'
        )
        for keys, expected_code, expected_marker in cases:
            with self.subTest(keys=keys):
                code, transcript, _ = run_pty(
                    [sys.executable, '-IB', '-c', probe],
                    [(b'Save these choices and apply home changes?', keys)],
                    env=self._env(),
                )
                self.assertEqual(code, expected_code, transcript.decode(errors='replace'))
                self.assertIn(expected_marker.encode(), transcript)
                self.assertIn(b'TTY_OK', transcript)
                self.assertIn(b'\x1b[?25h', transcript)

    def test_full_install_wizard_preview_edit_apply_over_pty(self):
        """Drive Steps 1->2->3->4 Preview -> Edit choices -> Apply over a real PTY."""
        with tempfile.TemporaryDirectory() as tmp:
            root_tmp = Path(tmp).resolve()
            home = root_tmp / 'home'
            home.mkdir()
            stub_bin = root_tmp / 'bin'
            stub_bin.mkdir()
            # Ensure starship is discoverable on PATH so shell activation is
            # deterministic even on runners (e.g. CI lint) without starship.
            starship_stub = stub_bin / 'starship'
            starship_stub.write_text('#!/bin/sh\nexit 0\n', encoding='utf-8')
            starship_stub.chmod(0o755)
            fake_root = home / '.dotfiles'
            (fake_root / '.config/nvim').mkdir(parents=True)
            (fake_root / '.config/nvim/init.lua').write_text('-- nvim\n', encoding='utf-8')
            (fake_root / '.localrc.example').write_text('# example\n', encoding='utf-8')
            (fake_root / 'install').write_text('#!/bin/bash\n', encoding='utf-8')

            runner = f"""
import os, signal, subprocess, sys
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0, {str(ROOT / 'lib')!r})
import home_setup
from home_worker import worker

home = Path({str(home)!r})
fake_root = Path({str(fake_root)!r})
real_script = str(Path({str(ROOT)!r}) / 'lib/install-home.sh')
use_sandbox = {_has_home_sandbox()!r}

def run_real_install_home(cmd, env, cwd, stage=None, *, step, online=False, interactive=False):
    if cmd[:1] == ['bash'] and cmd[1].endswith('lib/install-home.sh'):
        cmd = ['bash', real_script, *cmd[2:]]
        cwd = Path({str(ROOT)!r})
    if use_sandbox:
        return worker(cmd, env, cwd, stage, step=step, online=online, interactive=interactive)
    try:
        return subprocess.run(
            cmd, env=env, cwd=cwd, check=True,
            stdin=None if interactive else subprocess.DEVNULL,
            stdout=subprocess.PIPE,
        ).stdout
    except subprocess.CalledProcessError as error:
        if error.returncode in (-signal.SIGINT, 128 + signal.SIGINT):
            raise KeyboardInterrupt from None
        raise ValueError(f'{{step}} failed (exit status {{error.returncode}}).') from None

fake_pw = type('Pw', (), {{'pw_dir': str(home)}})()
with patch.object(home_setup, 'ROOT', fake_root), \\
     patch.object(home_setup.pwd, 'getpwuid', return_value=fake_pw), \\
     patch.object(home_setup, 'check_output_descriptors'), \\
     patch.object(home_setup, 'ensure_linux_sandbox'), \\
     patch.object(home_setup, 'worker', side_effect=run_real_install_home), \\
     patch.object(home_setup.sys, 'argv', ['home_setup.py', 'install']):
    try:
        home_setup.main()
    except (KeyboardInterrupt, EOFError):
        home_setup.create_ui().cancelled('Home setup cancelled.')
        sys.exit(130)
"""
            env = {
                'HOME': str(home),
                'PATH': f'{stub_bin}:{os.environ.get("PATH", "/usr/bin:/bin")}',
                'TERM': 'xterm-256color',
                'COLORTERM': 'truecolor',
                'LANG': 'en_US.UTF-8',
                'DOTFILES_UI': 'pills',
            }
            steps = [
                # Step 1: Up wraps to cyber-study-lab + Enter
                (b'Which machine profile?', b'\x1b[A\r'),
                # Step 2: Down (work) + Enter
                (b'Which identity should integrations use?', b'\x1b[B\r'),
                # Step 3: Enter keeps the private hook and SSH key disabled.
                (b'Space toggle', b'\r'),
                # Inspect the real paths, then return to the optional settings.
                (b'Save these choices and apply home changes?', b'd'),
                (b'~/.config/nvim/init.lua', b''),
                (b'Save these choices and apply home changes?', b'\x1b[C\x1b[C\r'),
                # Back at Step 3: Left -> Step 2
                (b'Space toggle', b'\x1b[D'),
                # Step 2: Down (work -> personal) + Enter
                (b'Which identity should integrations use?', b'\x1b[B\r'),
                # Step 3: Enter confirms
                (b'Space toggle', b'\r'),
                # Step 4 Preview: Right -> Apply to $HOME + Enter
                (b'Save these choices and apply home changes?', b'\x1b[C\r'),
            ]
            code, transcript, _ = run_pty(
                [sys.executable, '-IB', '-c', runner],
                steps,
                env=env,
                timeout=20.0,
            )
            self.assertEqual(code, 0, transcript.decode(errors='replace'))
            self.assertIn(b'Home setup complete', transcript)
            self.assertIn(b'(0/2 selected)', transcript)
            self.assertIn(b'4 applied', transcript)
            self.assertIn(b'3 profile file changes', transcript)
            self.assertIn(b'Apply 4 file changes', transcript)
            self.assertIn(b'Exit without applying', transcript)
            self.assertTrue((home / '.config/nvim/init.lua').is_symlink())
            conf = (home / '.config/dotfiles/machine.conf').read_text(encoding='utf-8')
            self.assertIn('role=cyber-study-lab', conf)
            self.assertIn('profile=personal', conf)

            # Sticky saved role= and profile= show pills in header and skip Steps 1 & 2 on re-run.
            steps_rerun = [
                (b'Space toggle', b'\r'),
                (b'Save these choices and apply home changes?', b'n'),
            ]
            code_rerun, transcript_rerun, _ = run_pty(
                [sys.executable, '-IB', '-c', runner],
                steps_rerun,
                env=env,
                timeout=20.0,
            )
            self.assertEqual(code_rerun, 0, transcript_rerun.decode(errors='replace'))
            self.assertIn(b'role: cyber-study-lab', transcript_rerun)
            self.assertIn(b'personal', transcript_rerun)
            self.assertNotIn(b'Which machine profile?', transcript_rerun)
            self.assertNotIn(b'Which identity should integrations use?', transcript_rerun)
            self.assertIn(b'0 planned file changes', transcript_rerun)
            self.assertIn(b'~/.config/nvim/init.lua', transcript_rerun)
            self.assertIn(b'Already linked', transcript_rerun)
            self.assertIn(b'Finish setup', transcript_rerun)
            self.assertNotIn(b'd Show files', transcript_rerun)

    def test_full_install_wizard_ctrl_c_at_preview_exits_130_with_zero_writes(self):
        """Ctrl+C and EOF at Step 4 Preview exit 130 and leave $HOME untouched."""
        for key in (b'\x03', b'\x04'):
            with tempfile.TemporaryDirectory() as tmp:
                home = Path(tmp).resolve()
                fake_root = home / '.dotfiles'
                (fake_root / '.config/nvim').mkdir(parents=True)
                (fake_root / '.config/nvim/init.lua').write_text('-- nvim\n', encoding='utf-8')
                (fake_root / '.localrc.example').write_text('# example\n', encoding='utf-8')
                (fake_root / 'install').write_text('#!/bin/bash\n', encoding='utf-8')

                runner = f"""
import os, signal, subprocess, sys
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0, {str(ROOT / 'lib')!r})
import home_setup
from home_worker import worker

home = Path({str(home)!r})
fake_root = Path({str(fake_root)!r})
real_script = str(Path({str(ROOT)!r}) / 'lib/install-home.sh')
use_sandbox = {_has_home_sandbox()!r}

def run_real_install_home(cmd, env, cwd, stage=None, *, step, online=False, interactive=False):
    if cmd[:1] == ['bash'] and cmd[1].endswith('lib/install-home.sh'):
        cmd = ['bash', real_script, *cmd[2:]]
        cwd = Path({str(ROOT)!r})
    if use_sandbox:
        return worker(cmd, env, cwd, stage, step=step, online=online, interactive=interactive)
    try:
        return subprocess.run(
            cmd, env=env, cwd=cwd, check=True,
            stdin=None if interactive else subprocess.DEVNULL,
            stdout=subprocess.PIPE,
        ).stdout
    except subprocess.CalledProcessError as error:
        if error.returncode in (-signal.SIGINT, 128 + signal.SIGINT):
            raise KeyboardInterrupt from None
        raise ValueError(f'{{step}} failed (exit status {{error.returncode}}).') from None

fake_pw = type('Pw', (), {{'pw_dir': str(home)}})()
with patch.object(home_setup, 'ROOT', fake_root), \\
     patch.object(home_setup.pwd, 'getpwuid', return_value=fake_pw), \\
     patch.object(home_setup, 'check_output_descriptors'), \\
     patch.object(home_setup, 'ensure_linux_sandbox'), \\
     patch.object(home_setup, 'worker', side_effect=run_real_install_home), \\
     patch.object(home_setup.sys, 'argv', ['home_setup.py', 'install']):
    try:
        home_setup.main()
    except (KeyboardInterrupt, EOFError):
        home_setup.create_ui().cancelled('Home setup cancelled.')
        sys.exit(130)
"""
                env = {
                    'HOME': str(home),
                    'PATH': os.environ.get('PATH', '/usr/bin:/bin'),
                    'TERM': 'xterm-256color',
                    'COLORTERM': 'truecolor',
                    'LANG': 'en_US.UTF-8',
                    'DOTFILES_UI': 'pills',
                }
                steps = [
                    (b'Which machine profile?', b'\x1bOA\r'),
                    (b'Which identity should integrations use?', b'\x1bOB\r'),
                    (b'Space toggle', b'\r'),
                    (b'Save these choices and apply home changes?', key),
                ]
                code, transcript, _ = run_pty(
                    [sys.executable, '-IB', '-c', runner],
                    steps,
                    env=env,
                    timeout=20.0,
                )
                self.assertEqual(code, 130, transcript.decode(errors='replace'))
                self.assertIn(b'Home setup cancelled.', transcript)
                self.assertIn(b'\x1b[?25h', transcript)
                # Only .dotfiles fixture exists under home; zero managed files written.
                self.assertEqual([p.name for p in home.iterdir()], ['.dotfiles'])


class HomeSetupPreviewEditLoopTests(unittest.TestCase):
    def test_preview_back_discards_changes_and_resumes_at_step_3(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp).resolve()
            fake_root = home / '.dotfiles'
            (fake_root / '.config/nvim').mkdir(parents=True)
            (fake_root / '.config/nvim/init.lua').write_text('-- nvim\n', encoding='utf-8')
            (fake_root / '.localrc.example').write_text('# example\n', encoding='utf-8')
            (fake_root / 'install').write_text('#!/bin/bash\n', encoding='utf-8')

            plan1 = (
                'Machine role: headless-ssh\n\x00'
                'headless-ssh\x00work\x00zsh/profiles/headless-ssh.zsh\x001\x000\x000\x00'
                'localrc\x00nvim\x00home_localrc=yes home_private_hook=no home_ssh_key=no\x00'
            ).encode()
            plan2 = (
                'Machine role: cyber-study-lab\n\x00'
                'cyber-study-lab\x00personal\x00zsh/profiles/kali-study.zsh\x001\x000\x000\x00'
                '\x00\x00home_localrc=no home_private_hook=no home_ssh_key=no\x00'
            ).encode()

            seen_envs = []

            def fake_worker(cmd, env, cwd, stage=None, *, step, online=False, interactive=False):
                seen_envs.append(dict(env))
                return plan1 if len(seen_envs) == 1 else plan2

            answers = iter(['b', 'y'])
            fake_pw = type('Pw', (), {'pw_dir': str(home)})()
            with patch.object(home_setup, 'ROOT', fake_root), \
                 patch.object(home_setup.pwd, 'getpwuid', return_value=fake_pw), \
                 patch.object(home_setup, 'check_output_descriptors'), \
                 patch.object(home_setup, 'ensure_linux_sandbox'), \
                 patch.object(home_setup, 'worker', side_effect=fake_worker), \
                 patch.object(home_setup.sys, 'argv', ['home_setup.py', 'install']), \
                 patch.object(home_setup.sys.stdin, 'isatty', return_value=True), \
                 patch.dict(os.environ, {
                     'HOME': str(home),
                     'XDG_CONFIG_HOME': str(home / '.config'),
                     'DOTFILES_UI': 'plain',
                     'DOTFILES_YES': '0',
                     'DOTFILES_NONINTERACTIVE': '0',
                 }, clear=False), \
                 patch('builtins.input', side_effect=lambda _='': next(answers)):
                home_setup.main()

            self.assertEqual(len(seen_envs), 2)
            self.assertNotIn('DOTFILES_WIZARD_RESUME', seen_envs[0])
            self.assertEqual(seen_envs[1].get('DOTFILES_WIZARD_RESUME'), '1')
            self.assertEqual(seen_envs[1].get('DOTFILES_SEED_ROLE'), 'headless-ssh')
            self.assertEqual(seen_envs[1].get('DOTFILES_SEED_IDENTITY'), 'work')
            self.assertEqual(seen_envs[1].get('DOTFILES_START_STEP'), '3')
            # The first plan's nvim link was discarded; only cyber-study-lab was applied.
            self.assertFalse((home / '.config/nvim/init.lua').exists())
            self.assertEqual((home / '.localrc').read_bytes(), b'# example\n')
            conf = (home / '.config/dotfiles/machine.conf').read_text(encoding='utf-8')
            self.assertNotIn('home_localrc=', conf)
            self.assertIn('role=cyber-study-lab', conf)
            self.assertIn('profile=personal', conf)


class SetupSystemWizardPtyTests(unittest.TestCase):
    def _env(self, home: Path, bin_dir: Path, ui: str = 'pills'):
        return {
            'HOME': str(home),
            'PATH': f'{bin_dir}:{os.environ.get("PATH", "/usr/bin:/bin")}',
            'TERM': 'xterm-256color',
            'COLORTERM': 'truecolor',
            'LANG': 'en_US.UTF-8',
            'DOTFILES_UI': ui,
        }

    def test_grouped_picker_selects_hidden_packages_and_skips_unavailable(self):
        items = [
            'base|1|base|package', '|group|2 other packages|',
            'extra|0|extra-tool|package', 'desktop|disabled|desktop-tool|Linux only',
        ]
        with tempfile.TemporaryDirectory() as tmp:
            script = 'source ./lib/io_handlers.sh; ui_multiselect_menu 1 0 Packages Selected "$@"'
            argv = ['bash', '-c', script, 'test-picker', *items]
            env = self._env(Path(tmp), Path(tmp))
            steps = [
                (b'2 other packages', b' j'),  # Uncheck base, move onto disclosure.
                ('Unavailable · Linux only'.encode(), b'j j '),  # Visible before attempting a toggle.
                (b'desktop-tool unavailable', b'h\r'),  # Collapse and confirm.
            ]
            code, transcript, selected = run_pty(
                argv, steps, env=env, cwd=ROOT, capture_stdout_pipe=True,
            )
            self.assertEqual(code, 0, transcript.decode(errors='replace'))
            self.assertEqual(selected.split(), [b'extra'])
            collapsed, expanded = transcript.split('▾'.encode(), 1)
            self.assertNotIn(b'extra-tool', collapsed)
            self.assertIn(b'extra-tool', expanded)
            self.assertIn(b'Linux only', expanded)

            # Toggle all while collapsed. Hidden eligible items count, disabled rows do not.
            code, transcript, selected = run_pty(
                argv, [(b'(1/2 selected)', b'a'), (b'(2/2 selected)', b'\r')],
                env=env, cwd=ROOT, capture_stdout_pipe=True,
            )
            self.assertEqual(code, 0, transcript.decode(errors='replace'))
            self.assertEqual(selected.split(), [b'base', b'extra'])

    def test_narrow_picker_marks_yay_unavailable_before_toggle(self):
        # A forced keyboard menu on a monochrome terminal, with room for
        # the status on each row and the focused item's reason in the footer.
        with tempfile.TemporaryDirectory() as tmp:
            env = self._env(Path(tmp), Path(tmp))
            env['TERM'] = 'dumb'
            script = 'stty cols 36 rows 18; source ./lib/io_handlers.sh; ui_multiselect_menu 0 0 Packages Selected "$@"'
            code, transcript, selected = run_pty(
                ['bash', '-c', script, 'test-picker', 'zsh|1|zsh|package',
                 '|group|1 other package|', 'yay|disabled|yay|Requires Arch Linux'],
                [(b'expand', b'j'), (b'yay  Unavailable', b'j'),
                 (b'Requires Arch Linux', b'\r')],
                env=env, cwd=ROOT, capture_stdout_pipe=True,
            )
            self.assertEqual(code, 0, transcript.decode(errors='replace'))
            self.assertEqual(selected.split(), [b'zsh'])

    def test_install_accepts_role_packages_as_defaults(self):
        for ui in ('pills', 'plain'):
            with self.subTest(ui=ui), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                env = self._env(root, root, ui=ui)
                if ui == 'pills':
                    accept = (b'Space toggle', b'\r')
                else:
                    accept = (b'Enter to continue', b'\n')
                steps = [accept]
                if ui == 'plain':
                    steps.extend([
                        (b'Apply these system actions?', b'b\n'),
                        (b'Enter to continue', b'+luarocks -tmux\n'),
                    ])
                steps.append((b'Apply these system actions?', b'n\n'))
                code, transcript, _ = run_pty(
                    ['bash', str(ROOT / 'setup-system'), 'install', '--role', 'headless-ssh'],
                    steps, env=env,
                )
                self.assertEqual(code, 0, transcript.decode(errors='replace'))
                # The confirmation names the full package set, without adding optional recipes.
                confirmed = transcript.split(b'Confirm install', 1)[1].split(b'Apply these system actions?')[0]
                self.assertIn(b'curl openssh zsh neovim ripgrep fd fzf', confirmed)
                self.assertNotIn(b'git_tools', confirmed)
                if ui == 'plain':
                    edited = transcript.rsplit(b'Confirm install', 1)[1].split(b'Apply these system actions?')[0]
                    self.assertIn(b'curl openssh zsh neovim ripgrep fd fzf', edited)
                    self.assertIn(b'luarocks', edited)
                    self.assertNotIn(b'tmux', edited)

    def test_setup_system_edits_defaults_and_keeps_extra_when_reopened(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            steps = [
                # Uncheck curl, move down through the eleven headless package defaults.
                (b'Space toggle', b' ' + b'j' * 11),
                (b'luarocks', b'j \r'),
                (b'Apply these system actions?', b'b'),
                (b'Space toggle', b'\r'),
                (b'Apply these system actions?', b'n'),
            ]
            code, transcript, _ = run_pty(
                ['bash', str(ROOT / 'setup-system'), 'install', '--role', 'headless-ssh'],
                steps, env=self._env(root, root),
            )
            self.assertEqual(code, 0, transcript.decode(errors='replace'))
            confirmations = transcript.split(b'Confirm install')[1:]
            self.assertEqual(len(confirmations), 2)
            for frame in confirmations:
                confirmed = frame.split(b'Apply these system actions?')[0]
                self.assertIn(b'openssh zsh neovim', confirmed)
                self.assertIn(b'luarocks', confirmed)
                self.assertNotIn(b'curl', confirmed)

    def test_setup_system_arrow_keys_multiselect_and_back_navigation(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            home = root / 'home'
            bin_dir = root / 'bin'
            home.mkdir()
            bin_dir.mkdir()
            calls = root / 'calls'
            for tool in ('brew', 'sudo'):
                stub = bin_dir / tool
                stub.write_text(f'#!/usr/bin/env bash\necho "{tool} $*" >> "{calls}"\n', encoding='utf-8')
                stub.chmod(0o755)
            steps = [
                # Step 1: Enter picks Install
                (b'System setup', b'\r'),
                # Step 2: Left arrow steps back to Step 1
                (b'Select packages & recipes', b'\x1b[D'),
                # Step 1: Down -> Update + Enter
                (b'System setup', b'\x1b[B\r'),
                # Step 2: Enter with 0 selected shows inline guard warning
                (b'Select packages & recipes', b'\r'),
                # After guard warning: Down, Down (curl -> openssh -> zsh), Space selects zsh, Enter
                (b'Select at least one item', b'\x1b[B\x1b[B \r'),
                # Step 3: Right, Right -> ← Edit selection + Enter -> back to Step 2
                (b'Enter = cancel', b'\x1b[C\x1b[C\r'),
                # Returning from confirmation preserves the single selected package.
                (b'(1/', b'\r'),
                # Step 3: Enter selects default Cancel -> clean exit 0
                (b'Enter = cancel', b'\r'),
            ]
            code, transcript, _ = run_pty(
                ['bash', str(ROOT / 'setup-system'), '--role', 'headless-ssh'],
                steps,
                env=self._env(home, bin_dir, ui='pills'),
            )
            self.assertEqual(code, 0, transcript.decode(errors='replace'))
            self.assertFalse(calls.exists())
            self.assertIn(b'\x1b[?25h', transcript)

    def test_setup_system_plain_fallback_back_and_invalid_reprompt(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            home = root / 'home'
            bin_dir = root / 'bin'
            home.mkdir()
            bin_dir.mkdir()
            calls = root / 'calls'
            for tool in ('brew', 'sudo'):
                stub = bin_dir / tool
                stub.write_text(f'#!/usr/bin/env bash\necho "{tool} $*" >> "{calls}"\n', encoding='utf-8')
                stub.chmod(0o755)
            steps = [
                (b'System setup', b'install\n'),
                (b'Enter to continue', b'b\n'),
                (b'System setup', b'install\n'),
                (b'Enter to continue', b'more\n'),
                (b'luarocks', b'definitely-not-an-action\n'),
                (b'Unavailable action: definitely-not-an-action', b'tmux luarocks\n'),
                (b'Apply these system actions?', b'b\n'),
                (b'Enter to continue', b'\n'),
                (b'Apply these system actions?', b'n\n'),
            ]
            code, transcript, _ = run_pty(
                ['bash', str(ROOT / 'setup-system'), '--role', 'headless-ssh'],
                steps,
                env=self._env(home, bin_dir, ui='plain'),
            )
            self.assertEqual(code, 0, transcript.decode(errors='replace'))
            self.assertEqual(transcript.count(b'Selected for install: tmux luarocks'), 2)
            self.assertFalse(calls.exists())

    def test_setup_system_ctrl_c_and_eof_restore_tty_and_exit_130(self):
        for key in (b'\x03', b'\x04'):
            with tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp).resolve()
                home = root / 'home'
                bin_dir = root / 'bin'
                home.mkdir()
                bin_dir.mkdir()
                stub = bin_dir / 'brew'
                stub.write_text('#!/usr/bin/env bash\nexit 0\n', encoding='utf-8')
                stub.chmod(0o755)
                wrapper = (
                    f'bash {str(ROOT / "setup-system")!r} install --role headless-ssh; rc=$?; '
                    'python3 -IB -c "import termios; a=termios.tcgetattr(0)[3]; '
                    'print(\'TTY_OK\' if (a & termios.ECHO) and (a & termios.ICANON) else \'TTY_BAD\')" >&2; '
                    'exit $rc'
                )
                code, transcript, _ = run_pty(
                    ['bash', '-c', wrapper],
                    [(b'Space toggle', key)],
                    env=self._env(home, bin_dir, ui='pills'),
                )
                self.assertEqual(code, 130, transcript.decode(errors='replace'))
                self.assertIn(b'System setup cancelled.', transcript)
                self.assertIn(b'TTY_OK', transcript)
                self.assertIn(b'\x1b[?25h', transcript)


if __name__ == '__main__':
    unittest.main()
