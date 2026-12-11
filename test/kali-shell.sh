#!/usr/bin/env bash
# Exercise the role shell after a machine-local Kali zshrc in a fresh terminal.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
export HOME="$fixture/home" ZDOTDIR="$fixture/home" TERM=xterm-256color
mkdir -p "$HOME/.dotfiles/zsh" "$HOME/bin"
cp -R "$root/zsh/profiles" "$root/zsh/starship" "$root/zsh/base_keybinds.zsh" "$HOME/.dotfiles/zsh/"
cp -R "$root/lib" "$HOME/.dotfiles/lib"
printf "\nbindkey '^Xq' backward-word\n" >> "$HOME/.dotfiles/zsh/base_keybinds.zsh"
cat > "$HOME/.zshrc" <<'ZSH'
export KALI_LOCAL_LINE=kept
source "$HOME/.dotfiles/zsh/profiles/kali-study.zsh"
ZSH
cat > "$HOME/bin/tmux" <<'TMUX'
#!/bin/sh
echo unexpected-tmux
exit 1
TMUX
chmod +x "$HOME/bin/tmux"
for tool in zoxide atuin; do
  printf '#!/bin/sh\necho "%s $*" >> "$HOME/integrations"\n' "$tool" > "$HOME/bin/$tool"
  chmod +x "$HOME/bin/$tool"
done
export PATH="$HOME/bin:$PATH" SSH_TTY=/dev/pts/fixture SSH_CONNECTION='fixture'
script -qec "zsh -ic 'print -- local=\$KALI_LOCAL_LINE; bindkey \"^Xq\"; [[ \$PROMPT == *starship* ]] && print starship=1'" /dev/null > "$fixture/out"
grep -q 'local=kept' "$fixture/out"
grep -q '"\^Xq" backward-word' "$fixture/out" || { echo 'FAIL: Kali shell did not load shared keys'; exit 1; }
grep -q 'starship=1' "$fixture/out"
grep -Fxq 'zoxide init zsh' "$HOME/integrations"
grep -Fxq 'atuin init zsh --disable-up-arrow' "$HOME/integrations"
if grep -q unexpected-tmux "$fixture/out"; then exit 1; fi

# Login PATHs can already contain ~/.local/bin after other directories.
PATH="$PATH:$HOME/.local/bin" zsh -ic '
  source "$DOTFILES/zsh/profiles/kali-study.zsh"
  [[ $path[1] == "$HOME/.local/bin" && $path[(Ie)$HOME/.local/bin] == 1 ]]
'
