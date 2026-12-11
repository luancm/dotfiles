"""Semantic UI facade with pluggable renderers (pills / plain / custom)."""
from __future__ import annotations

import importlib
import os
import sys
from typing import Any, Mapping, Optional, TextIO

from ui.palette import Palette

DEFAULT_INTERACTIVE_STYLE = 'pills'
FALLBACK_STYLE = 'plain'


def select_style(
    style: Optional[str] = None,
    *,
    stream: Optional[TextIO] = None,
    env: Optional[Mapping[str, str]] = None,
) -> str:
    """Resolve the active UI renderer style from explicit arg, env vars, and TTY."""
    environ = os.environ if env is None else env
    if style:
        return style.strip().lower()
    if environ.get('NO_COLOR', '') != '':
        return FALLBACK_STYLE
    requested = environ.get('DOTFILES_UI', '').strip().lower()
    if requested:
        return requested
    if environ.get('TERM', '').lower() == 'dumb':
        return FALLBACK_STYLE
    target = stream or sys.stdout
    if getattr(target, 'isatty', lambda: False)():
        return DEFAULT_INTERACTIVE_STYLE
    return FALLBACK_STYLE


def create_ui(
    style: Optional[str] = None,
    *,
    stream: Optional[TextIO] = None,
    err_stream: Optional[TextIO] = None,
    env: Optional[Mapping[str, str]] = None,
) -> Any:
    """Instantiate a renderer by name. New renderers only need a module in lib/ui/renderers/."""
    environ = os.environ if env is None else env
    chosen = select_style(style, stream=stream, env=environ)
    explicit_non_plain = bool(
        (style and style.strip().lower() != FALLBACK_STYLE)
        or (environ.get('DOTFILES_UI', '').strip().lower() not in ('', FALLBACK_STYLE))
    )
    palette = Palette.from_env(stream, environ, force_color=explicit_non_plain)
    try:
        module = importlib.import_module(f'ui.renderers.{chosen}')
        factory = getattr(module, 'create_renderer')
        return factory(palette, stream=stream, err_stream=err_stream)
    except (ImportError, AttributeError):
        module = importlib.import_module(f'ui.renderers.{FALLBACK_STYLE}')
        return module.create_renderer(palette, stream=stream, err_stream=err_stream)
