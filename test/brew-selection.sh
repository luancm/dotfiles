#!/usr/bin/env bash
# Drive the Mac system menu with a recording Homebrew adapter. No packages change.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
export HOME=$fixture/home CALLS=$fixture/calls HOMEBREW_CASK_OPTS="--appdir=$fixture/home/Applications"
mkdir -p "$HOME" "$fixture/bin" "$fixture/repo/homebrew"
cp "$root/setup-system" "$fixture/repo/"
cp -R "$root/lib" "$fixture/repo/"
cp "$root/homebrew/Brewfile" "$fixture/repo/homebrew/"
echo 'skip-me' > "$fixture/repo/homebrew/exclude.local"
cat > "$fixture/bin/brew" <<'BREW'
#!/usr/bin/env bash
printf '%s|%s\n' "$HOMEBREW_CASK_OPTS" "$*" >> "$CALLS"
case "$1 $2 ${3:-}" in
  'bundle list --formula') printf '%s\n' zsh skip-me-formula ;;
  'bundle list --cask') echo ghostty ;;
  'outdated --formula --quiet') printf '%s\n' zsh skip-me-formula unrelated ;;
  'outdated --cask --quiet') printf '%s\n' ghostty unrelated-app ;;
esac
BREW
chmod +x "$fixture/bin/brew"
export PATH="$fixture/bin:$PATH"
# Supply a terminal on stdin on both BSD and Linux.
for mode in Install Update; do
  DOTFILES_UI=plain OSTYPE=darwin python3 - "$fixture/repo/setup-system" "$mode" <<'PY'
import os, pty, subprocess, sys
master, slave = pty.openpty()
try:
    proc = subprocess.Popen(['bash', sys.argv[1]], stdin=slave)
    os.write(master, (sys.argv[2] + '\nbrewfile\ny\n').encode())
    if proc.wait(timeout=15):
        sys.exit(1)
finally:
    os.close(master)
    os.close(slave)
PY
done
grep -Fq -- "$HOMEBREW_CASK_OPTS|bundle install --no-upgrade" "$CALLS"
grep -Fxq -- "$HOMEBREW_CASK_OPTS|upgrade --formula zsh" "$CALLS"
grep -Fxq -- "$HOMEBREW_CASK_OPTS|upgrade --cask ghostty" "$CALLS"
if grep -E '\|upgrade .*unrelated|\|upgrade .*skip-me' "$CALLS"; then
  echo 'FAIL: setup-system requested an unselected or excluded upgrade'
  exit 1
fi
echo 'PASS: Brewfile install destination and selected upgrades'
