"""Plain CI-safe renderer preserving the classic [ .. ] / [ OK ] / [ !! ] / [FAIL] format."""
from __future__ import annotations

from pathlib import Path
import sys
from typing import Any, Iterable, Mapping, Optional, Sequence, TextIO, Tuple

from ui.home_review import show_managed_paths
from ui.palette import Palette


class PlainRenderer:
    """Exact plain-text renderer for CI, non-TTY pipes, NO_COLOR, and DOTFILES_UI=plain."""

    style = 'plain'

    def __init__(
        self,
        palette: Optional[Palette] = None,
        *,
        stream: Optional[TextIO] = None,
        err_stream: Optional[TextIO] = None,
    ) -> None:
        self.palette = palette or Palette(color_enabled=False, truecolor=False, powerline=False)
        self.stream = stream or sys.stdout
        self.err_stream = err_stream or sys.stderr

    def _emit(self, text: str, *, err: bool = False) -> None:
        target = self.err_stream if err else self.stream
        print(text, file=target, flush=True)

    def banner(
        self,
        app: str = 'dotfiles',
        *,
        title: Optional[str] = None,
        accent: str = 'mauve',
        pills: Optional[Sequence[Tuple[str, str, str]]] = None,
        subtitle: Optional[str] = None,
    ) -> None:
        return None

    def phase(
        self,
        title: str,
        *,
        color: str = 'blue',
        detail: Optional[str] = None,
        rail_color: Optional[str] = None,
    ) -> None:
        return None

    def info(self, message: str) -> None:
        self._emit(f'[ .. ] {message}')

    def success(self, message: str) -> None:
        self._emit(f'[ OK ] {message}')

    def warn(self, message: str) -> None:
        self._emit(f'[ !! ] {message}')

    def error(self, message: str) -> None:
        self._emit(f'[FAIL] {message}', err=True)

    def step(
        self,
        label: str,
        *,
        elapsed_ms: Optional[float] = None,
        status: str = 'info',
    ) -> None:
        if status == 'ok':
            self.success(label)
        elif status == 'warn':
            self.warn(label)
        elif status == 'error':
            self.error(label)
        else:
            self.info(label)

    def plan(self, plan_obj: Any, *, private_active: bool = False) -> None:
        for line in plan_obj.description.splitlines():
            self.info(line)

    def changes(
        self,
        entries: Mapping[Path, Tuple[Any, Any]],
        home: Path,
        *,
        unchanged_count: int = 0,
        unchanged_paths: Optional[Iterable[Path]] = None,
        verbose: bool = False,
    ) -> None:
        for path, (old, new) in entries.items():
            verb = 'Remove' if new is None else 'Create' if old is None else 'Change'
            self.info(f'{verb} ~/{path.relative_to(home)}')
        show_managed_paths(self, home, unchanged_paths)

    def review_row(self, label: str, value: str) -> None:
        self.info(f'{label:<20}  {value}')

    def confirm_apply(self, *, allow_back: bool = True, apply_label: str = 'Apply',
                      allow_details: bool = False) -> str:
        self.info(f'y = {apply_label}    Enter / n = Exit without applying')
        shortcuts = []
        if allow_back:
            shortcuts.append('b = Edit choices')
        if allow_details:
            shortcuts.append('d = Show files')
        if shortcuts:
            self.info('    '.join(shortcuts))
        return input('[ ?? ] Save these choices and apply home changes? [y/N] ')

    def footer(
        self,
        message: str,
        *,
        pills: Optional[Sequence[Tuple[str, str, str]]] = None,
        elapsed_s: Optional[float] = None,
        ok: bool = True,
    ) -> None:
        if ok:
            self.success(message)
        else:
            self.warn(message)

    def cancelled(self, message: str) -> None:
        print(f'\n[ !! ] {message}', file=self.err_stream, flush=True)

    def stopped(self, message: str) -> str:
        return f'[FAIL] {message}'


def create_renderer(
    palette: Palette,
    *,
    stream: Optional[TextIO] = None,
    err_stream: Optional[TextIO] = None,
) -> PlainRenderer:
    return PlainRenderer(palette, stream=stream, err_stream=err_stream)
