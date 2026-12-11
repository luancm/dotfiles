"""Catppuccin palette loader and ANSI / 24-bit truecolor rendering primitives."""
from __future__ import annotations

import os
from pathlib import Path
import sys
from typing import Dict, Mapping, Optional, TextIO, Tuple

# Built-in Catppuccin Mocha fallback matching lib/ui/palette.env.
MOCHA_FALLBACK: Dict[str, str] = {
    'flavor': 'mocha',
    'base': '#1e1e2e',
    'mantle': '#181825',
    'crust': '#11111b',
    'surface0': '#313244',
    'surface1': '#45475a',
    'overlay0': '#6c7086',
    'overlay1': '#7f849c',
    'overlay2': '#9399b2',
    'subtext0': '#a6adc8',
    'text': '#cdd6f4',
    'mauve': '#cba6f7',
    'lavender': '#b4befe',
    'blue': '#89b4fa',
    'sapphire': '#74c7ec',
    'teal': '#94e2d5',
    'green': '#a6e3a1',
    'yellow': '#f9e2af',
    'peach': '#fab387',
    'red': '#f38ba8',
}

# 16-color ANSI SGR fallback codes (fg, bg) for terminals without truecolor.
ANSI_16: Dict[str, Tuple[int, int]] = {
    'crust': (30, 40),
    'mantle': (30, 40),
    'base': (30, 40),
    'surface0': (90, 100),
    'surface1': (90, 100),
    'overlay0': (90, 100),
    'overlay1': (90, 100),
    'overlay2': (37, 47),
    'subtext0': (37, 47),
    'text': (97, 107),
    'mauve': (95, 105),
    'lavender': (95, 105),
    'blue': (94, 104),
    'sapphire': (96, 106),
    'teal': (36, 46),
    'green': (92, 102),
    'yellow': (93, 103),
    'peach': (33, 43),
    'red': (91, 101),
}

DEFAULT_PALETTE_PATH = Path(__file__).resolve().parent / 'palette.env'


def load_palette_env(path: Optional[Path] = None) -> Dict[str, str]:
    """Parse KEY=VALUE pairs from palette.env, overlaid onto MOCHA_FALLBACK."""
    colors = dict(MOCHA_FALLBACK)
    target = path or DEFAULT_PALETTE_PATH
    try:
        raw = target.read_text(encoding='utf-8')
    except OSError:
        return colors
    for line in raw.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith('#') or '=' not in stripped:
            continue
        key, value = stripped.split('=', 1)
        key = key.strip()
        value = value.strip()
        if key and value:
            colors[key] = value
    return colors


def _hex_to_rgb(hex_value: str) -> Optional[Tuple[int, int, int]]:
    cleaned = hex_value.lstrip('#')
    if len(cleaned) != 6:
        return None
    try:
        return int(cleaned[0:2], 16), int(cleaned[2:4], 16), int(cleaned[4:6], 16)
    except ValueError:
        return None


def supports_truecolor(env: Optional[Mapping[str, str]] = None) -> bool:
    """Return True when the terminal advertises 24-bit color (or Ghostty/modern TTY)."""
    environ = os.environ if env is None else env
    colorterm = environ.get('COLORTERM', '').lower()
    if 'truecolor' in colorterm or '24bit' in colorterm:
        return True
    term = environ.get('TERM', '').lower()
    if any(token in term for token in ('ghostty', 'kitty', 'wezterm', 'direct')):
        return True
    term_program = environ.get('TERM_PROGRAM', '').lower()
    if term_program in ('ghostty', 'wezterm', 'iterm.app', 'kitty', 'vscode'):
        return True
    return False


def supports_utf8(stream: Optional[TextIO] = None, env: Optional[Mapping[str, str]] = None) -> bool:
    """Return True when UTF-8 output is supported for rounded pill glyphs."""
    environ = os.environ if env is None else env
    if environ.get('DOTFILES_UI_ASCII') == '1':
        return False
    if environ.get('TERM', '').lower() == 'dumb':
        return False
    for key in ('LC_ALL', 'LC_CTYPE', 'LANG'):
        val = environ.get(key, '')
        if val:
            return 'utf-8' in val.lower() or 'utf8' in val.lower()
    target = stream or sys.stdout
    encoding = getattr(target, 'encoding', None) or ''
    return 'utf' in encoding.lower()


def supports_color(
    stream: Optional[TextIO] = None,
    env: Optional[Mapping[str, str]] = None,
    force: bool = False,
) -> bool:
    """Respect NO_COLOR, dumb terminals, and TTY status."""
    environ = os.environ if env is None else env
    if environ.get('NO_COLOR', '') != '':
        return False
    if environ.get('TERM', '').lower() == 'dumb':
        return False
    if force:
        return True
    target = stream or sys.stdout
    return bool(getattr(target, 'isatty', lambda: False)())


class Palette:
    """Color and pill helper bound to a parsed Catppuccin palette and stream."""

    def __init__(
        self,
        colors: Optional[Dict[str, str]] = None,
        *,
        color_enabled: bool = True,
        truecolor: bool = True,
        powerline: bool = True,
    ) -> None:
        self.colors = colors or load_palette_env()
        self.flavor = self.colors.get('flavor', 'mocha')
        self.color_enabled = color_enabled
        self.truecolor = truecolor
        self.powerline = powerline

    @classmethod
    def from_env(
        cls,
        stream: Optional[TextIO] = None,
        env: Optional[Mapping[str, str]] = None,
        *,
        force_color: bool = False,
        palette_path: Optional[Path] = None,
    ) -> 'Palette':
        return cls(
            load_palette_env(palette_path),
            color_enabled=supports_color(stream, env, force=force_color),
            truecolor=supports_truecolor(env),
            powerline=supports_utf8(stream, env),
        )

    def fg(self, name: str) -> str:
        if not self.color_enabled:
            return ''
        if self.truecolor:
            rgb = _hex_to_rgb(self.colors.get(name, ''))
            if rgb is not None:
                return f'\033[38;2;{rgb[0]};{rgb[1]};{rgb[2]}m'
        code = ANSI_16.get(name)
        return f'\033[{code[0]}m' if code else ''

    def bg(self, name: str) -> str:
        if not self.color_enabled:
            return ''
        if self.truecolor:
            rgb = _hex_to_rgb(self.colors.get(name, ''))
            if rgb is not None:
                return f'\033[48;2;{rgb[0]};{rgb[1]};{rgb[2]}m'
        code = ANSI_16.get(name)
        return f'\033[{code[1]}m' if code else ''

    @property
    def reset(self) -> str:
        return '\033[0m' if self.color_enabled else ''

    @property
    def bold(self) -> str:
        return '\033[1m' if self.color_enabled else ''

    @property
    def dim(self) -> str:
        return '\033[2m' if self.color_enabled else ''

    def paint(
        self,
        text: str,
        *,
        fg: Optional[str] = None,
        bg: Optional[str] = None,
        bold: bool = False,
        dim: bool = False,
    ) -> str:
        if not self.color_enabled:
            return text
        parts = []
        if bold:
            parts.append(self.bold)
        if dim:
            parts.append(self.dim)
        if fg:
            parts.append(self.fg(fg))
        if bg:
            parts.append(self.bg(bg))
        if not parts:
            return text
        return ''.join(parts) + text + self.reset

    def pill(self, text: str, bg: str, fg: str = 'crust', *, bold: bool = True) -> str:
        """Render a tmux-style Catppuccin pill with rounded Nerd Font caps on UTF-8 TTYs."""
        if not self.color_enabled:
            return f'[{text}]'
        body = self.paint(f' {text} ', fg=fg, bg=bg, bold=bold)
        if self.powerline:
            left = self.paint('\ue0b6', fg=bg)
            right = self.paint('\ue0b4', fg=bg)
            return f'{left}{body}{right}'
        return body
