#!/usr/bin/env bash
# Run in a disposable Kali environment, with or without a desktop session.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd -P)
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
export HOME="$fixture/home" XDG_CONFIG_HOME="$fixture/home/.config"
mkdir -p "$XDG_CONFIG_HOME/dotfiles"
conf="$XDG_CONFIG_HOME/dotfiles/machine.conf"
printf 'profile=work\nai_backend=none\n' > "$conf"
cp "$conf" "$fixture/before"
"$root/install" --preview --role kali-study > "$fixture/preview" 2>&1 || true
grep -qx 'Machine role: kali-study' "$fixture/preview" || { echo 'FAIL: Kali role missing from install preview'; exit 1; }
grep -qx 'Integration identity: work' "$fixture/preview"
grep -qx 'System packages: zsh starship' "$fixture/preview"
grep -qx 'tmux startup: manual' "$fixture/preview"
cmp "$fixture/before" "$conf"
printf 'role=kali-study\n' >> "$conf"
"$root/install" --preview > "$fixture/saved"
cmp "$fixture/preview" "$fixture/saved"
cp "$fixture/before" "$conf"
"$root/install" --preview > "$fixture/legacy"
grep -qx 'Machine role: default' "$fixture/legacy"
grep -qx 'tmux startup: auto-attach' "$fixture/legacy"
[[ $(find "$HOME" -type f) == "$conf" ]]
"$root/setup-system" --preview --role kali-study > "$fixture/system" 2>&1 || true
grep -qx 'System packages: zsh starship' "$fixture/system" || { echo 'FAIL: setup-system does not preview the role packages'; exit 1; }
printf 'kali-study\nwork\nn\n' | script -qec "bash '$root/install'" /dev/null > "$fixture/menu" || true
grep -q 'tmux startup: manual' "$fixture/menu" || { echo 'FAIL: bare install did not preview the selected role'; exit 1; }
cmp "$fixture/before" "$conf"
[[ $(find "$HOME" -type f) == "$conf" ]]
