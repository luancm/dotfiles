#!/usr/bin/env bash
# Linux integration test. Start in an unprivileged user namespace with bwrap available.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
bwrap=$(command -v bwrap)
mkdir -p "$fixture"/{remote,home,tools}
git -C "$root" ls-files -z > "$fixture/paths"
tar -C "$root" --null -T "$fixture/paths" -cf - | tar -xf - -C "$fixture/remote"
git -C "$fixture/remote" init -q
git -C "$fixture/remote" add --pathspec-from-file="$fixture/paths" --pathspec-file-nul
git_fixture() {
  git -C "$fixture/remote" -c user.name=Fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false commit -qm "$1"
}
git_fixture baseline
printf 'dev:x:%s:%s:Fixture:/home/dev:/bin/bash\n' "$(id -u)" "$(id -g)" > "$fixture/passwd"
extra_mounts=()
run() {
    "$bwrap" --unshare-all --die-with-parent --ro-bind /usr /usr --symlink usr/bin /bin \
      --symlink usr/lib /lib --symlink usr/lib64 /lib64 --ro-bind /etc /etc \
      --ro-bind "$fixture/os-release" /etc/os-release --ro-bind "$fixture/passwd" /etc/passwd \
      --dev /dev --proc /proc --tmpfs /tmp --dir /fixture --bind "$fixture/outside" /fixture/outside --bind "$fixture/home/$distro" /home/dev \
      "${extra_mounts[@]}" --dir /tools --ro-bind "$bwrap" /tools/bwrap --ro-bind "$fixture/remote" /remote \
      --chdir /home/dev --clearenv --setenv HOME /home/dev --setenv USER dev \
      --setenv TERM xterm-256color --setenv PATH /home/dev/bin:/tools:/usr/local/bin:/usr/bin:/bin -- "$@" | cat
}
printf initial > "$fixture/outside"
for distro in kali arch; do
  printf 'ID=%s\n' "$distro" > "$fixture/os-release"
  mkdir -p "$fixture/home/$distro"
  run git clone -q --no-local /remote /home/dev/.dotfiles
  run bash -c 'mkdir -p ~/bin; printf "#!/bin/sh\necho fixture-tmux\n" > ~/bin/tmux; chmod +x ~/bin/tmux; echo "export USER_LINE=kept" > ~/.zshrc'
  if [[ $distro == arch ]]; then
    run git config --global user.name Fixture
    run git config --global user.email fixture@example.invalid
  fi
  role=default; [[ $distro != kali ]] || role=kali-study
  if [[ $distro == arch ]]; then run bash /remote/test/arch-system-update.sh; fi
  if [[ $distro == kali ]]; then
    run bash -c 'mkdir -p ~/.config/dotfiles; printf "profile=work\nai_backend=none\n" > ~/.config/dotfiles/machine.conf'
    run .dotfiles/install --preview > "$fixture/legacy"
    grep -qx 'Machine role: default' "$fixture/legacy"
    run .dotfiles/setup-system --preview --role kali-study > "$fixture/system"
    grep -qx 'System packages: zsh starship' "$fixture/system"
    run bash /remote/test/system-role.sh
    touch "$fixture/disabled"
    extra_mounts=(--ro-bind "$fixture/disabled" "$(command -v starship)")
    run .dotfiles/install --role kali-study --yes
    run grep -qx 'export USER_LINE=kept' .zshrc
    if run grep -q 'source ' .zshrc; then echo 'FAIL: shell enabled with missing starship'; exit 1; fi
    extra_mounts=()
    run bash -c 'printf "profile=work\nai_backend=none\n" > ~/.config/dotfiles/machine.conf'
    if run bash -c '.dotfiles/install --preview >/tmp/redirected'; then
      echo 'FAIL: setup accepted an outside output file'; exit 1
    fi
    run .dotfiles/install --preview --role kali-study > "$fixture/preview"
    grep -qx 'System packages: zsh starship' "$fixture/preview"
    run bash -c 'printf "kali-study\nwork\n\nn\n" | script -qec ".dotfiles/install" /dev/null' > "$fixture/menu"
    grep -q 'tmux startup: manual' "$fixture/menu"
    run bash -c '! grep -q ^role= ~/.config/dotfiles/machine.conf'
    run bash -c 'printf "kali-study\nwork\n\ny\n" | script -qec ".dotfiles/install" /dev/null' > "$fixture/applied"
    identity=work
  else
    run bash -c 'mkdir -p ~/.config/dotfiles; printf "profile=personal\n" > ~/.config/dotfiles/machine.conf'
    run .dotfiles/install --yes
    identity=personal
    run bash -c '[[ -n $(find ~/.config/opencode -type l -print -quit) ]]'
  fi
  run .dotfiles/install --yes
  run .dotfiles/install --preview > "$fixture/saved"
  grep -qx "Machine role: $role" "$fixture/saved"
  run grep -qx "role=$role" .config/dotfiles/machine.conf
  run grep -qx "profile=$identity" .config/dotfiles/machine.conf
  if [[ $distro == arch ]]; then
    run bash -c '[[ $(git config --global user.name) == Fixture ]]' || { echo 'FAIL: existing Git identity was lost'; exit 1; }
  fi
done
printf "\nbindkey '^Xq' backward-word\n" >> "$fixture/remote/zsh/base_keybinds.zsh"
git -C "$fixture/remote" add -- zsh/base_keybinds.zsh
git_fixture binding
for distro in kali arch; do
  printf 'ID=%s\n' "$distro" > "$fixture/os-release"
  run .dotfiles/update --yes
  run .dotfiles/update --yes
  run bash -c '[[ $(git -C ~/.dotfiles rev-parse HEAD) == $(git -C /remote rev-parse HEAD) ]]'
  # Feed keystrokes to a fresh interactive shell. Suppress input echo so the
  # markers can only come from the shell evaluating the commands at its prompt.
  run env SSH_TTY=/dev/pts/fixture script -qE never -ec 'zsh -i' /dev/null > "$fixture/terminal" <<'KEYS'
print -r -- "user=$USER_LINE"
bindkey '^Xq'
[[ $PROMPT == *starship* ]] && print -r -- "prompt-$(print ready)"
exit 0
KEYS
  grep -q 'user=kept' "$fixture/terminal"
  grep -q "Xq.*backward-word" "$fixture/terminal"
  grep -q prompt-ready "$fixture/terminal"
  if [[ $distro == arch ]]; then grep -q fixture-tmux "$fixture/terminal"; else ! grep -q fixture-tmux "$fixture/terminal" || exit 1; fi
  if [[ $distro == kali ]]; then
    run bash -c 'mkdir -p ~/.dotfiles-private; cp /remote/test/fixtures/private-install ~/.dotfiles-private/install; chmod +x ~/.dotfiles-private/install'
    # The control and the hook use the exact same writable external file.
    run bash -c 'printf control > /fixture/outside'
    run strace -f -qq -e trace=%file -o /home/dev/hook.trace .dotfiles/install --private-hook --yes
    run test -f hook-output
    run grep -E 'openat.*"/fixture/outside".*O_WRONLY.*= -1 EROFS' hook.trace
    [[ $(cat "$fixture/outside") == control ]]
    run bash -c 'cp ~/.config/dotfiles/machine.conf ~/before; printf "\n\n\nn\n" | script -qec ".dotfiles/install --forget-answers" /dev/null; cmp ~/before ~/.config/dotfiles/machine.conf' > "$fixture/reset"
    run .dotfiles/install --no-private-hook --role default --yes
    run test -L .config/nvim/init.lua
    run bash -c 'mkdir -p ~/.config/ghostty; echo mine > ~/.config/ghostty/user-owned; .dotfiles/install --role kali-study --yes; test ! -L ~/.config/nvim/init.lua && grep -qx mine ~/.config/ghostty/user-owned'
  fi
  # Git metadata belongs to the standalone clone. Even a readable external
  # metadata file must be identified before Git starts a fetch.
  run bash -c 'mv ~/.dotfiles/.git/config ~/.dotfiles/.git/config.saved; ln -s /remote/.git/config ~/.dotfiles/.git/config'
  if run bash -c '.dotfiles/update --yes 2>&1' > "$fixture/git-output" 2>&1; then
    echo 'FAIL: update accepted redirected Git metadata'; exit 1
  fi
  grep -Fq 'Refusing redirected Git metadata: .git/config' "$fixture/git-output" || {
    cat "$fixture/git-output" >&2
    echo 'FAIL: update passed redirected metadata to Git'; exit 1
  }
  run bash -c 'unlink ~/.dotfiles/.git/config; mv ~/.dotfiles/.git/config.saved ~/.dotfiles/.git/config'
  # Both checks go through the public entry point and preserve the destination.
  before=$(cat "$fixture/home/$distro/.config/dotfiles/machine.conf")
  ln "$fixture/home/$distro/.zshrc" "$fixture/shared-zshrc"
  if run .dotfiles/install --yes; then echo 'FAIL: accepted shared .zshrc'; exit 1; fi
  unlink "$fixture/shared-zshrc"
  mkdir -p "$fixture/external-config"
  extra_mounts=(--bind "$fixture/external-config" /home/dev/.config/dotfiles)
  if run .dotfiles/install --yes; then echo 'FAIL: accepted redirected config mount'; exit 1; fi
  extra_mounts=()
  [[ -z $(ls -A "$fixture/external-config") ]]
  [[ $(cat "$fixture/home/$distro/.config/dotfiles/machine.conf") == "$before" ]]
  echo "PASS: $distro role, repeat install, fast-forward updates and SSH terminal"
done
