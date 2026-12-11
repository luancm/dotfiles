#!/usr/bin/env bash
# Render the theme files from one Catppuccin palette with whiskers
# (https://github.com/catppuccin/whiskers). Edit the templates in themes/,
# not the generated files.
# Usage: themes/render.sh          write the generated files
#        themes/render.sh --check  fail if a generated file is out of date
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

flavor=mocha

# Load shared CLI UI helpers when available.
if [[ -r lib/io_handlers.sh ]]; then
  DOTFILES="$PWD"
  export DOTFILES
  # shellcheck source=lib/io_handlers.sh
  source lib/io_handlers.sh
else
  log_info() { printf '[ .. ] %s\n' "$1"; }
  log_success() { printf '[ OK ] %s\n' "$1"; }
  log_warn() { printf '[ !! ] %s\n' "$1"; }
  log_error() { printf '[FAIL] %s\n' "$1"; }
  ui_banner() { :; }
  ui_footer() { :; }
fi

# template:output. For output#block, only the lines between the
# "themes/render.sh: begin <block>" and "... end <block>" comments change.
targets=(
  themes/hyprland.lua.tera:.config/hypr/themes/catppuccin.lua
  themes/gtk.css.tera:.config/themes/catppuccin/colors.css
  themes/ghostty.conf.tera:.config/themes/catppuccin/ghostty.conf
  themes/regreet.css.tera:system_configs/etc/greetd/regreet.css
  themes/wayle-palette.toml.tera:.config/wayle/config.toml#palette
  themes/cli-palette.env.tera:lib/ui/palette.env
)

mode='write'
case "${1:-}" in
  --check) mode='check' ;;
  '') ;;
  *) echo "usage: $0 [--check]" >&2; exit 2 ;;
esac

if ! command -v whiskers > /dev/null; then
  log_error 'whiskers not found; get it from https://github.com/catppuccin/whiskers/releases' >&2
  exit 1
fi

ui_banner themes mauve "title:render" "flavor:$flavor" "mode:$mode"

# Print FILE with the lines between the BLOCK markers replaced by FRAGMENT.
splice() {
  local file="$1" block="$2" fragment="$3"
  local begin="themes/render.sh: begin $block" end="themes/render.sh: end $block"
  if ! grep -qF "$begin" "$file" || ! grep -qF "$end" "$file"; then
    echo "$file: missing the '$block' marker comments" >&2
    return 1
  fi
  awk -v begin="$begin" -v end="$end" -v fragment="$fragment" '
    index($0, end) { skip = 0 }
    !skip { print }
    index($0, begin) { while ((getline line < fragment) > 0) print line; skip = 1 }
  ' "$file"
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

stale=0
updated=0
for target in "${targets[@]}"; do
  template="${target%%:*}"
  output="${target#*:}"
  block=''
  if [[ "$output" == *'#'* ]]; then
    block="${output#*#}"
    output="${output%%#*}"
  fi

  whiskers "$template" -f "$flavor" > "$tmp/rendered"
  if [[ -n "$block" ]]; then
    splice "$output" "$block" "$tmp/rendered" > "$tmp/new"
  else
    cp "$tmp/rendered" "$tmp/new"
  fi

  if [[ -f "$output" ]] && cmp -s "$tmp/new" "$output"; then
    continue
  fi
  if [[ "$mode" == check ]]; then
    log_warn "Out of date: $output (run themes/render.sh)" >&2
    if [[ -f "$output" ]]; then
      diff -u "$output" "$tmp/new" >&2 || true
    fi
    stale=1
  else
    mkdir -p "$(dirname "$output")"
    cp "$tmp/new" "$output"
    log_success "Wrote $output"
    updated=$((updated + 1))
  fi
done

if [[ "$mode" == check ]]; then
  if (( stale == 0 )); then
    ui_footer 'Up to date' "All ${#targets[@]} Catppuccin $flavor theme files match."
  fi
else
  if (( updated == 0 )); then
    ui_footer 'Up to date' "All ${#targets[@]} Catppuccin $flavor theme files are current."
  else
    ui_footer 'Rendered' "Updated $updated of ${#targets[@]} Catppuccin $flavor theme files."
  fi
fi
exit "$stale"
