#!/usr/bin/env bash
# Worker for the disposable-home experiment. Run inside the installer sandbox.
set -euo pipefail
export DOTFILES="$HOME/.dotfiles"
git clone --quiet --no-local -- "$1" "$DOTFILES"
bash "$DOTFILES/lib/secure_localrc.sh"
if [[ $# -eq 2 ]]; then
  git clone --quiet --no-local -- "$2" "$HOME/.dotfiles-private"
  bash "$DOTFILES/lib/run_private_hook.sh" install
fi
