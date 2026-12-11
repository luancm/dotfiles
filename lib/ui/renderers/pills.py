"""Direction 1 renderer: λ Editorial + tmux-style Catppuccin pills."""
from __future__ import annotations

import os
from pathlib import Path
import re
import select
import sys
import termios
from typing import Any, Iterable, List, Mapping, Optional, Sequence, TextIO, Tuple

from ui.home_review import show_managed_paths
from ui.palette import Palette

_ANSI_RE = re.compile(r'\x1b\[[0-9;]*[A-Za-z]')


def _visible_len(text: str) -> int:
    return len(_ANSI_RE.sub('', text))


def _truncate(text: str, max_len: int) -> str:
    if max_len <= 0:
        return ''
    if len(text) <= max_len:
        return text
    if max_len == 1:
        return '…'
    return text[: max_len - 1] + '…'


def _format_duration(elapsed_ms: float) -> str:
    if elapsed_ms < 1000:
        return f'{int(round(elapsed_ms))}ms'
    return f'{elapsed_ms / 1000.0:.1f}s'


def _format_elapsed_s(elapsed_s: float) -> str:
    if elapsed_s < 1.0:
        return f'{elapsed_s:.2f}s'
    return f'{elapsed_s:.1f}s'


class PillsRenderer:
    """Airy editorial layout with Catppuccin pills, phase diamonds, and vertical rails."""

    style = 'pills'

    def __init__(
        self,
        palette: Optional[Palette] = None,
        *,
        stream: Optional[TextIO] = None,
        err_stream: Optional[TextIO] = None,
    ) -> None:
        self.palette = palette or Palette.from_env(stream)
        self.stream = stream or sys.stdout
        self.err_stream = err_stream or sys.stderr
        self._rail_color = 'surface1'

    def _emit(self, text: str = '', *, err: bool = False) -> None:
        target = self.err_stream if err else self.stream
        print(text, file=target, flush=True)

    def _terminal_cols(self) -> int:
        try:
            return os.get_terminal_size(self.stream.fileno()).columns
        except (OSError, ValueError, AttributeError):
            pass
        try:
            return int(os.environ.get('COLUMNS', '0') or '0')
        except ValueError:
            return 0

    def _layout_width(self) -> int:
        cols = self._terminal_cols()
        if cols <= 0:
            return 76
        return min(max(cols - 2, 56), 84)

    def _content_width(self) -> int:
        return self._layout_width() - 2

    def _box_width(self) -> int:
        cw = self._content_width()
        cols = self._terminal_cols()
        if cols > 0 and cols - 3 < cw:
            return max(cols - 3, 32)
        return cw

    def _split_line(self, left: str, right: str = '', *, width: Optional[int] = None) -> str:
        target = self._content_width() if width is None else width
        if not right:
            return left
        left_w = _visible_len(left)
        right_w = _visible_len(right)
        gap = target - left_w - right_w
        if gap >= 2:
            return f'{left}{" " * gap}{right}'
        return f'{left}  {right}'

    def _rule(self, color: str = 'surface1') -> str:
        return '  ' + self.palette.paint('─' * self._content_width(), fg=color)

    def _rail(self, color: Optional[str] = None) -> str:
        return self.palette.paint('│', fg=color or self._rail_color)

    def _box_top(self, box_w: int) -> str:
        p = self.palette
        return '  ' + p.paint('╭' + '─' * (box_w - 2) + '╮', fg='surface1')

    def _box_bottom(self, box_w: int) -> str:
        p = self.palette
        return '  ' + p.paint('╰' + '─' * (box_w - 2) + '╯', fg='surface1')

    def _box_row(self, content: str, box_w: int) -> str:
        p = self.palette
        inner_w = box_w - 2
        pad = max(0, inner_w - _visible_len(content))
        edge = p.paint('│', fg='surface1')
        return f'  {edge}{content}{" " * pad}{edge}'

    def banner(
        self,
        app: str = 'dotfiles',
        *,
        title: Optional[str] = None,
        accent: str = 'mauve',
        pills: Optional[Sequence[Tuple[str, str, str]]] = None,
        subtitle: Optional[str] = None,
    ) -> None:
        p = self.palette
        cw = self._content_width()
        badge = p.pill(f'λ {app}', accent, 'crust', bold=True)
        left = f'{badge}  {p.paint(title, fg="text", bold=True)}' if title else badge
        right_parts = [
            p.pill(label, bg, fg, bold=(fg == 'crust'))
            for label, bg, fg in (pills or ())
        ]
        right = ' '.join(right_parts)

        self._emit('')
        if right and _visible_len(left) + 2 + _visible_len(right) <= cw:
            self._emit('  ' + self._split_line(left, right, width=cw))
        elif right:
            self._emit('  ' + left)
            self._emit('  ' + right)
        else:
            self._emit('  ' + left)
        self._emit(self._rule('surface1'))
        if subtitle:
            self._emit('  ' + p.paint(subtitle, fg='subtext0'))

    def phase(
        self,
        title: str,
        *,
        color: str = 'blue',
        detail: Optional[str] = None,
        rail_color: Optional[str] = None,
    ) -> None:
        p = self.palette
        self._rail_color = rail_color or 'surface1'
        diamond = p.paint('◆', fg=color, bold=True)
        heading = p.paint(title, fg='text', bold=True)
        left = f'{diamond} {heading}'
        right = p.paint(detail, fg='overlay1') if detail else ''
        self._emit('')
        self._emit('  ' + self._split_line(left, right))

    def info(self, message: str) -> None:
        p = self.palette
        dot = p.paint('•', fg='blue')
        self._emit(f'  {self._rail()}  {dot} {p.paint(message, fg="text")}')

    def success(self, message: str) -> None:
        p = self.palette
        tick = p.paint('✓', fg='green', bold=True)
        self._emit(f'  {self._rail()}  {tick} {p.paint(message, fg="text")}')

    def warn(self, message: str) -> None:
        p = self.palette
        bang = p.paint('!', fg='yellow', bold=True)
        self._emit(f'  {self._rail("yellow")}  {bang} {p.paint(message, fg="yellow")}')

    def error(self, message: str) -> None:
        p = self.palette
        cross = p.paint('✗', fg='red', bold=True)
        self._emit(f'  {self._rail("red")}  {cross} {p.paint(message, fg="red")}', err=True)

    def step(
        self,
        label: str,
        *,
        elapsed_ms: Optional[float] = None,
        status: str = 'info',
    ) -> None:
        p = self.palette
        icons = {
            'info': ('·', 'blue', 'text', None),
            'ok': ('✓', 'green', 'text', None),
            'warn': ('!', 'yellow', 'yellow', 'yellow'),
            'error': ('✗', 'red', 'red', 'red'),
        }
        glyph, glyph_fg, text_fg, rail_override = icons.get(status, ('·', 'blue', 'text', None))
        left = (
            f'{self._rail(rail_override)}  {p.paint(glyph, fg=glyph_fg, bold=True)} '
            f'{p.paint(label, fg=text_fg)}'
        )
        right = p.paint(_format_duration(elapsed_ms), fg='overlay1') if elapsed_ms is not None else ''
        self._emit('  ' + self._split_line(left, right))

    def _kv_compact(self, key: str, rendered_value: str) -> None:
        p = self.palette
        k = p.paint(f'{key:<10}', fg='overlay1')
        self._emit(f'  {self._rail()}  {k} {rendered_value}')

    def review_row(self, label: str, value: str) -> None:
        p = self.palette
        key = p.paint(f'{label:<20}', fg='text')
        self._emit(f'  {self._rail()}  {key}  {p.paint(value, fg="subtext0")}')

    def plan(self, plan_obj: Any, *, private_active: bool = False) -> None:
        p = self.palette
        tmux_mode = ''
        warnings: List[str] = []
        for raw in plan_obj.description.splitlines():
            line = raw.strip()
            if line.startswith('tmux startup:'):
                tmux_mode = line.split(':', 1)[1].strip()
            elif line.startswith('Shell setup needs '):
                warnings.append(line)

        self.phase('Home plan', color='mauve', detail='writes confined to $HOME', rail_color='surface1')

        shell_val = p.paint(plan_obj.shell, fg='text')
        if tmux_mode:
            shell_val += ' ' + p.paint(f'(tmux: {tmux_mode})', fg='overlay1')
        self._kv_compact('shell', shell_val)

        groups = plan_obj.groups.split() if plan_obj.groups else []
        sep = p.paint(' · ', fg='overlay0')
        if groups:
            configs_val = sep.join(p.paint(g, fg='text') for g in groups)
        else:
            configs_val = p.paint('none', fg='overlay1')
        self._kv_compact('configs', configs_val)

        choice_pairs = plan_obj.choices.split() if plan_obj.choices else []
        action_tokens: List[str] = []
        if choice_pairs:
            for pair in choice_pairs:
                if '=' not in pair:
                    continue
                key, val = pair.split('=', 1)
                name = key[5:] if key.startswith('home_') else key
                if val == 'yes':
                    action_tokens.append(p.paint(name, fg='green'))
                else:
                    action_tokens.append(p.paint(f'{name} (off)', fg='overlay1'))
        elif plan_obj.actions:
            for name in plan_obj.actions.split():
                action_tokens.append(p.paint(name, fg='green'))
        actions_val = sep.join(action_tokens) if action_tokens else p.paint('none', fg='overlay1')
        self._kv_compact('actions', actions_val)

        for warning in warnings:
            self.warn(warning)

        self._emit(
            f'  {self._rail()}  {p.paint("·", fg="overlay1")} '
            f'{p.paint("System packages available separately via", fg="overlay1")} '
            f'{p.paint("./setup-system", fg="mauve")}'
        )

    def changes(
        self,
        entries: Mapping[Path, Tuple[Any, Any]],
        home: Path,
        *,
        unchanged_count: int = 0,
        unchanged_paths: Optional[Iterable[Path]] = None,
        verbose: bool = False,
    ) -> None:
        p = self.palette
        created = sum(1 for old, new in entries.values() if old is None and new is not None)
        changed = sum(1 for old, new in entries.values() if old is not None and new is not None)
        removed = sum(1 for _, new in entries.values() if new is None)
        counts = []
        if created:
            counts.append(f'{created} create')
        if changed:
            counts.append(f'{changed} change')
        if removed:
            counts.append(f'{removed} remove')
        detail = ' · '.join(counts) if counts else 'already up to date'

        self.phase('Planned changes', color='blue', detail=detail, rail_color='surface1')
        if not entries:
            self._emit(
                f'  {self._rail()}  {p.paint("·", fg="overlay1")} '
                f'{p.paint("Nothing to change — $HOME is already up to date.", fg="subtext0")}'
            )
        else:
            for path, (old, new) in entries.items():
                rel = path.relative_to(home)
                if new is None:
                    tag = p.paint('- Remove', fg='red', bold=True)
                    dest = p.paint(f'~/{rel}', fg='red')
                elif old is None:
                    tag = p.paint('+ Create', fg='teal', bold=True)
                    dest = p.paint(f'~/{rel}', fg='teal')
                else:
                    tag = p.paint('~ Change', fg='blue', bold=True)
                    dest = p.paint(f'~/{rel}', fg='blue')
                self._emit(f'  {self._rail()}  {tag} {dest}')

        show_managed_paths(self, home, unchanged_paths)

    def _read_raw_key(self, fd: int) -> str:
        """Read one raw keystroke or arrow escape sequence from TTY fd."""
        b = os.read(fd, 1)
        if not b:
            return 'EOF'
        if b == b'\x03':
            return 'CTRL_C'
        if b == b'\x04':
            return 'EOF'
        if b in (b'\r', b'\n'):
            return 'ENTER'
        if b == b'\x1b':
            ready, _, _ = select.select([fd], [], [], 0.05)
            if ready:
                b2 = os.read(fd, 1)
                if b2 in (b'[', b'O'):
                    ready2, _, _ = select.select([fd], [], [], 0.05)
                    if ready2:
                        b3 = os.read(fd, 1)
                        arrow = {
                            b'A': 'UP',
                            b'B': 'DOWN',
                            b'C': 'RIGHT',
                            b'D': 'LEFT',
                        }.get(b3)
                        if arrow is not None:
                            return arrow
                        # Drain extended CSI sequences (e.g. ESC [ 1 ; 5 C).
                        if b2 == b'[' and b3 in b'0123456789;?':
                            while select.select([fd], [], [], 0.02)[0]:
                                ch = os.read(fd, 1)
                                if not ch or (0x40 <= ch[0] <= 0x7E):
                                    break
            return 'ESC'
        try:
            ch = b.decode('ascii', errors='ignore')
        except UnicodeDecodeError:
            return 'OTHER'
        if ch in ('h', 'k'):
            return 'LEFT'
        if ch in ('l', 'j'):
            return 'RIGHT'
        if ch in ('y', 'Y'):
            return 'YES'
        if ch in ('n', 'N'):
            return 'NO'
        if ch in ('b', 'B'):
            return 'BACK'
        if ch in ('d', 'D'):
            return 'DETAILS'
        if ch in ('q', 'Q'):
            return 'CTRL_C'
        return 'OTHER'

    def confirm_apply(self, *, allow_back: bool = True, apply_label: str = 'Apply',
                      allow_details: bool = False) -> str:
        p = self.palette
        stdin_tty = bool(getattr(sys.stdin, 'isatty', lambda: False)())
        out_tty = bool(getattr(self.stream, 'isatty', lambda: False)())
        if stdin_tty and out_tty:
            try:
                fd = sys.stdin.fileno()
                old_attrs = termios.tcgetattr(fd)
            except (OSError, ValueError, termios.error):
                old_attrs = None
            if old_attrs is not None:
                return self._confirm_apply_raw(fd, old_attrs, allow_back, apply_label, allow_details)

        box_w = self._box_width()
        inner_w = box_w - 2
        qbadge = p.pill('?', 'peach', 'crust', bold=True)
        question = p.paint('Save these choices and apply home changes?', fg='text', bold=True)

        choices = [f'{p.paint("[y]", fg="green", bold=True)} {apply_label}',
                   f'{p.paint("[N]", fg="peach", bold=True)} Exit without applying']
        if allow_back:
            choices.append(f'{p.paint("[b]", fg="lavender", bold=True)} Edit choices')
        if allow_details:
            choices.append(f'{p.paint("[d]", fg="blue", bold=True)} Show files')

        line1 = f' {qbadge} {question}'
        hint_r = p.paint('Enter skips', fg='overlay1')
        if _visible_len(line1) + 2 + _visible_len(hint_r) <= inner_w - 1:
            line1 = self._split_line(line1, hint_r, width=inner_w - 1)
        self._emit('')
        self._emit(self._box_top(box_w))
        self._emit(self._box_row(line1, box_w))
        for choice in choices:
            self._emit(self._box_row(f'  {choice}', box_w))
        self._emit(self._box_bottom(box_w))
        return input('  ' + p.paint('❯ ', fg='peach', bold=True))

    def _confirm_apply_raw(self, fd: int, old_attrs: list, allow_back: bool,
                           apply_label: str, allow_details: bool) -> str:
        p = self.palette
        options: List[Tuple[str, str, str]] = [
            ('n', 'Exit without applying', 'peach'),
            ('y', apply_label, 'green'),
        ]
        if allow_back:
            options.append(('b', 'Edit choices', 'lavender'))

        box_w = self._box_width()
        inner_w = box_w - 2
        qbadge = p.pill('?', 'peach', 'crust', bold=True)
        question_raw = 'Save these choices and apply home changes?'
        max_q = max(16, inner_w - _visible_len(qbadge) - 4)
        question = p.paint(_truncate(question_raw, max_q), fg='text', bold=True)
        hint = '←/→ select · Enter confirm'
        if allow_details:
            hint = 'd Show files · ' + hint
        nav_hint = p.paint(_truncate(hint, inner_w - 3), fg='subtext0')

        idx = 0
        drawn = False
        total_lines = 0

        def draw() -> None:
            nonlocal drawn, total_lines
            buf = []
            if drawn:
                buf.append(f'\033[{total_lines}A\r')
            else:
                buf.append('\n')

            l1 = f' {qbadge} {question}'
            lines = []
            row = ''
            for i, (_code, label, color) in enumerate(options):
                if i == idx:
                    button = p.pill(label, color, 'crust', bold=True)
                else:
                    button = p.pill(label, 'surface0', 'subtext0', bold=False)
                if row and _visible_len(row) + 2 + _visible_len(button) >= inner_w:
                    lines.append(row)
                    row = ''
                row = f'{row}  {button}' if row else f' {button}'
            lines.append(row)
            lines.append(' ' + nav_hint)
            total_lines = len(lines) + 3

            buf.append(f'\033[2K{self._box_top(box_w)}\n')
            buf.append(f'\033[2K{self._box_row(l1, box_w)}\n')
            for line in lines:
                buf.append(f'\033[2K{self._box_row(line, box_w)}\n')
            buf.append(f'\033[2K{self._box_bottom(box_w)}\n')
            self.stream.write(''.join(buf))
            self.stream.flush()
            drawn = True

        def finish(code: str) -> str:
            self.stream.write(f'\033[{total_lines}A\r\033[J')
            if code == 'y':
                tick = p.paint('✓', fg='green', bold=True)
                self.stream.write(f'  {self._rail()}  {tick} {p.paint(apply_label, fg="text", bold=True)}\n')
            elif code == 'b':
                self.stream.write(f'  {self._rail()}  {p.paint("← Edit choices", fg="lavender", bold=True)}\n')
            elif code == 'n':
                self.stream.write(f'  {self._rail()}  {p.paint("Exit without applying", fg="subtext0")}\n')
            self.stream.flush()
            return code

        # Enter raw mode (keep OPOST intact so \n -> \r\n still works) BEFORE
        # emitting the prompt so the first keypress is never lost or echoed.
        new_attrs = list(old_attrs)
        new_attrs[3] = new_attrs[3] & ~(termios.ECHO | termios.ICANON | termios.ISIG)
        new_cc = list(new_attrs[6])
        new_cc[termios.VMIN] = 1
        new_cc[termios.VTIME] = 0
        new_attrs[6] = new_cc
        termios.tcsetattr(fd, termios.TCSADRAIN, new_attrs)
        self.stream.write('\033[?25l')
        self.stream.flush()

        try:
            draw()
            while True:
                key = self._read_raw_key(fd)
                if key in ('LEFT', 'UP'):
                    idx = (idx - 1) % len(options)
                    draw()
                elif key in ('RIGHT', 'DOWN'):
                    idx = (idx + 1) % len(options)
                    draw()
                elif key == 'ENTER':
                    return finish(options[idx][0])
                elif key == 'YES':
                    return finish('y')
                elif key == 'NO':
                    return finish('n')
                elif key == 'BACK' and allow_back:
                    return finish('b')
                elif key == 'DETAILS' and allow_details:
                    return finish('d')
                elif key == 'CTRL_C':
                    raise KeyboardInterrupt
                elif key == 'EOF':
                    raise EOFError
        finally:
            termios.tcsetattr(fd, termios.TCSADRAIN, old_attrs)
            self.stream.write('\033[?25h')
            self.stream.flush()

    def footer(
        self,
        message: str,
        *,
        pills: Optional[Sequence[Tuple[str, str, str]]] = None,
        elapsed_s: Optional[float] = None,
        ok: bool = True,
    ) -> None:
        p = self.palette
        cw = self._content_width()
        glyph = p.paint('λ', fg='mauve' if ok else 'yellow', bold=True)
        clean_msg = message.rstrip('.') if elapsed_s is not None else message
        left = f'{glyph} {p.paint(clean_msg, fg="text", bold=not ok)}'
        if elapsed_s is not None:
            left += ' ' + p.paint(f'in {_format_elapsed_s(elapsed_s)}', fg='overlay1')
        right_parts = [
            p.pill(label, bg, fg, bold=(fg == 'crust'))
            for label, bg, fg in (pills or ())
        ]
        right = ' '.join(right_parts)

        self._emit('')
        self._emit(self._rule('surface1'))
        if right and _visible_len(left) + 2 + _visible_len(right) <= cw:
            self._emit('  ' + self._split_line(left, right, width=cw))
        elif right:
            self._emit('  ' + left)
            self._emit('  ' + right)
        else:
            self._emit('  ' + left)
        self._emit('')

    def cancelled(self, message: str) -> None:
        p = self.palette
        bang = p.paint('!', fg='yellow', bold=True)
        print(f'\n  {bang}  {p.paint(message, fg="yellow")}', file=self.err_stream, flush=True)

    def stopped(self, message: str) -> str:
        p = self.palette
        cross = p.paint('✗', fg='red', bold=True)
        return f'  {cross}  {p.paint(message, fg="red")}'


def create_renderer(
    palette: Palette,
    *,
    stream: Optional[TextIO] = None,
    err_stream: Optional[TextIO] = None,
) -> PillsRenderer:
    return PillsRenderer(palette, stream=stream, err_stream=err_stream)
