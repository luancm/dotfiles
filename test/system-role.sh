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
[[ $1 == show && ( $2 == zsh || $2 == luarocks ) ]]
STUB
chmod +x "$fixture/bin/sudo" "$fixture/bin/apt-cache"
# Foreign tools can appear on a Kali workstation's PATH.
ln -s /bin/false "$fixture/bin/pacman"
ln -s /bin/false "$fixture/bin/yay"
export PATH="$fixture/bin:$PATH"
"$root/setup-system" update --role default --preview > "$fixture/out"
grep -Eq '(^| )starship( |$)' "$fixture/out"
grep -Fxq 'System actions: none' "$fixture/out"
XDG_CURRENT_DESKTOP=Hyprland "$root/setup-system" install --role default --preview > "$fixture/out"
grep -Eq '(^| )atuin-import( |$)' "$fixture/out"
for recipe in yay session_management wayle; do
  grep -Eq "^Unavailable: $recipe \\(.+\\)" "$fixture/out"
  if sed -n '/^System actions:/,$p' "$fixture/out" | grep -v '^Unavailable:' | grep -Eq "(^| )$recipe( |$)"; then exit 1; fi
done
system_menu() { script -qec "DOTFILES_UI=plain bash '$root/setup-system'" /dev/null > "$fixture/out"; }
printf 'Install\nyay\nzsh\nn\n' | system_menu
grep -Eq '^Unavailable here: .*\byay\b' "$fixture/out"
grep -Fq 'Unavailable action: yay' "$fixture/out"
[[ ! -e $CALLS ]]
printf 'Install\nzsh\ny\n' | system_menu
grep -Fqx 'DEBIAN_FRONTEND=noninteractive apt install -y zsh' "$CALLS"
: > "$CALLS"
# Install one package outside the Kali defaults. Reject an incompatible recipe,
# and make sure no other profile packages reach apt after the replacement.
printf 'Install\nmore\nbrewfile\nluarocks\ny\n' | system_menu
grep -Fq 'Unavailable action: brewfile' "$fixture/out"
[[ $(grep 'apt install' "$CALLS") == 'DEBIAN_FRONTEND=noninteractive apt install -y luarocks' ]]
: > "$CALLS"
if printf 'Install\natuin zsh\ny\n' | system_menu; then
  echo 'FAIL: setup reported success for an unavailable package'; exit 1
fi
grep -Fq 'Packages unavailable in apt: atuin' "$fixture/out"
[[ $(grep 'apt install' "$CALLS") == 'DEBIAN_FRONTEND=noninteractive apt install -y zsh' ]]
: > "$CALLS"
printf 'Update\nzsh\ny\n' | system_menu
grep -Fqx 'apt-get install --only-upgrade --yes -- zsh' "$CALLS"
if grep -q 'starship' "$CALLS"; then echo 'unselected package requested'; exit 1; fi

# Select an existing release install on a Kali host whose apt index lacks
# Starship. Use a disposable pin and tarball through the real checksum path.
mkdir -p "$fixture/checkout" "$fixture/release" "$HOME/.local/bin"
cp -R "$root/lib" "$root/setup-system" "$fixture/checkout/"
root=$fixture/checkout
export ARCHIVE="$fixture/starship.tar.gz"
printf '#!/bin/sh\necho old-release\n' > "$HOME/.local/bin/starship"
printf '#!/bin/sh\necho new-release\n' > "$fixture/release/starship"
chmod +x "$HOME/.local/bin/starship" "$fixture/release/starship"
tar -czf "$ARCHIVE" -C "$fixture/release" starship
checksum=$(sha256sum "$ARCHIVE" | cut -d' ' -f1)
printf '\nSTARSHIP_VERSION=v9.9.9\nSTARSHIP_SHA256_X86_64=%s\nSTARSHIP_SHA256_AARCH64=%s\n' \
  "$checksum" "$checksum" >> "$root/lib/versions.env"
cat > "$fixture/bin/curl" <<'STUB'
#!/usr/bin/env bash
set -eu
while [[ $1 != -o ]]; do shift; done
printf '%s\n' "$3" >> "$CALLS"
cp "$ARCHIVE" "$2"
STUB
chmod +x "$fixture/bin/curl"
export PATH="$HOME/.local/bin:$PATH"
: > "$CALLS"
printf 'Update\nstarship\nn\n' | system_menu
[[ ! -s $CALLS && $(starship) == old-release ]]
printf 'Update\nstarship\ny\n' | system_menu
[[ $(starship) == new-release ]] || { echo 'FAIL: selected release Starship was not updated'; exit 1; }
grep -Eq '^https://github.com/starship/starship/releases/download/v9\.9\.9/starship-(x86_64|aarch64)-unknown-linux-musl.tar.gz$' "$CALLS"
if grep -q apt "$CALLS"; then echo 'FAIL: release update also requested apt'; exit 1; fi
"$root/setup-system" update --preview > "$fixture/out"
grep -Fq 'v9.9.9' "$fixture/out"
grep -Fq '.local/bin/starship' "$fixture/out"
echo invalid > "$ARCHIVE"
if printf 'Update\nstarship\ny\n' | system_menu; then echo 'FAIL: accepted a bad release checksum'; exit 1; fi
[[ $(starship) == new-release ]]

mv "$HOME/.local/bin/starship" "$fixture/other-install"
ln -s "$fixture/other-install" "$HOME/.local/bin/starship"
printf '#!/bin/sh\ntest "$1 $2" = "-s starship"\n' > "$fixture/bin/dpkg"
chmod +x "$fixture/bin/dpkg"
: > "$CALLS"
printf 'Update\nstarship\ny\n' | system_menu
grep -Fqx 'apt-get install --only-upgrade --yes -- starship' "$CALLS"
[[ -L $HOME/.local/bin/starship && $(starship) == new-release ]]
