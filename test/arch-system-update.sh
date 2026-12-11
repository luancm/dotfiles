#!/usr/bin/env bash
# Run with Arch's os-release and a disposable HOME. Record every package command.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd -P)
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
export HOME="$fixture/home" CALLS="$fixture/calls" TERM=xterm
mkdir -p "$HOME" "$fixture/bin"
cat > "$fixture/bin/sudo" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CALLS"
STUB
cat > "$fixture/bin/pacman" <<'STUB'
#!/usr/bin/env bash
echo 'unexpected direct pacman call' >> "$CALLS"
exit 1
STUB
chmod +x "$fixture/bin/sudo" "$fixture/bin/pacman"
export PATH="$fixture/bin:$PATH"

"$root/setup-system" update --preview > "$fixture/out"
grep -Fq 'sudo pacman -Syu' "$fixture/out" || { echo 'FAIL: preview omitted the full upgrade command'; exit 1; }
[[ ! -e $CALLS ]]
menu() { script -qec "DOTFILES_UI=plain bash '$root/setup-system'" /dev/null > "$fixture/out"; }
printf 'Update\nzsh\nn\n' | menu
[[ ! -e $CALLS ]]
printf 'Update\nzsh\ny\n\n' | menu
grep -Fq 'kernel' "$fixture/out"
[[ ! -e $CALLS ]]
printf 'Update\nzsh\ny\ny\n' | menu
[[ $(cat "$CALLS") == 'pacman -Syu' ]]
