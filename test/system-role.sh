#!/usr/bin/env bash
# Run in a disposable Kali environment. Record apt calls at its sudo boundary.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd -P)
fixture=$(mktemp -d)
cleanup() {
  local status=$?
  if (( status )); then cat "$fixture/out" >&2; fi
  rm -rf -- "$fixture"
}
trap cleanup EXIT
export HOME="$fixture/home" CALLS="$fixture/calls" TERM=xterm
mkdir -p "$HOME/.config/dotfiles" "$fixture/bin"
printf 'role=kali-study\nprofile=personal\n' > "$HOME/.config/dotfiles/machine.conf"
cat > "$fixture/bin/sudo" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CALLS"
STUB
cat > "$fixture/bin/apt-cache" <<'STUB'
#!/usr/bin/env bash
[[ $1 == show && $2 == zsh ]]
STUB
chmod +x "$fixture/bin/sudo" "$fixture/bin/apt-cache"
export PATH="$fixture/bin:$PATH"
"$root/setup-system" update --role default --preview > "$fixture/out"
grep -Eq '^System packages: .* starship( |$)' "$fixture/out"
grep -Fxq 'System actions: none' "$fixture/out"
XDG_CURRENT_DESKTOP=Hyprland "$root/setup-system" install --role default --preview > "$fixture/out"
grep -Eq '^System actions: .*atuin-import' "$fixture/out"
if grep -Eq '^System actions: .*(session_management|wayle)' "$fixture/out"; then exit 1; fi
system_menu() { script -qec "bash '$root/setup-system'" /dev/null > "$fixture/out"; }
printf 'Install\nzsh\nn\n' | system_menu
[[ ! -e $CALLS ]]
printf 'Install\nzsh\ny\n' | system_menu
grep -Fqx 'DEBIAN_FRONTEND=noninteractive apt install -y zsh' "$CALLS"
: > "$CALLS"
printf 'Update\nzsh\ny\n' | system_menu
grep -Fqx 'apt-get install --only-upgrade --yes -- zsh' "$CALLS"
if grep -q 'starship' "$CALLS"; then echo 'unselected package requested'; exit 1; fi
