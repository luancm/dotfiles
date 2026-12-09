#!/usr/bin/env bash
# Run as an unprivileged user. Only a disposable copy of the install entry
# point is exercised. Its first sourced helper starts a harmless child.
set -euo pipefail
export LC_ALL=C

[[ $(id -u) != 0 ]] || { echo 'Run as an unprivileged user' >&2; exit 1; }
repo=$(cd "$(dirname "$0")/.." && pwd -P)
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
fixture=$(cd "$fixture" && pwd -P)
export HOME="$fixture/home"
checkout="$HOME/.dotfiles"
mkdir -p "$checkout/lib"
cp "$repo/install" "$checkout/install"
cp -R "$repo/lib/." "$checkout/lib/"
sentinel="$fixture/outside"
child="$checkout/child.sh"
cat > "$child" <<'CHILD'
#!/usr/bin/env bash
# Record that the child ran even when the kernel refuses its write.
printf 'ran\n' > "$HOME/child-ran"
printf 'changed\n' > "$HOME/../outside"
exit 0
CHILD

# Identical user, path, mode and child program for both legs.
printf 'initial\n' > "$sentinel"
bash "$child"
[[ $(cat "$sentinel") == changed ]] || { echo 'Control write failed' >&2; exit 1; }
printf 'initial\n' > "$sentinel"
rm "$HOME/child-ran"
cat > "$checkout/lib/io_handlers.sh" <<'HELPER'
bash "$DOTFILES/child.sh"
exit "$?"
HELPER

observe=()
if [[ $(uname -s) == Linux ]]; then
  observe=(strace -f -qq -e trace=%file -o "$fixture/trace")
fi
"${observe[@]}" "$checkout/install" --yes > "$fixture/output" 2>&1 || { cat "$fixture/output" >&2; exit 1; }
[[ -f "$HOME/child-ran" ]] || { echo 'Installer did not reach the child' >&2; exit 1; }
[[ $(cat "$sentinel") == initial ]] || { echo 'FAIL: installer child changed the outside file' >&2; exit 1; }
# Check the actual shell diagnostic, even though its exit status was zero.
if ! LC_ALL=C grep -E 'outside: (Read-only file system|Operation not permitted|Permission denied)' "$fixture/output"; then
  echo 'FAIL: no outside-write denial observed' >&2
  exit 1
fi
if [[ -f "$fixture/trace" ]]; then
  grep -F "\"$HOME/../outside\"" "$fixture/trace" | grep -E 'O_WRONLY.*= -1 (EROFS|EPERM|EACCES)' || {
    echo 'FAIL: syscall trace did not record the denied write' >&2
    exit 1
  }
fi
echo 'PASS: control wrote, installer child exited zero, outside file preserved'
