#!/usr/bin/env bash
# Synthetic accounts and read-only system fixtures, with no live checkout or host sockets.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
for tool in bwrap strace starship tmux zsh; do
    command -v "$tool" >/dev/null || { echo "Smoke test needs $tool on PATH" >&2; exit 1; }
done
test/brew-selection.sh
exec test/profile-roundtrip.sh
