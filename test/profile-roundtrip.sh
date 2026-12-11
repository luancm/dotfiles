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
settings=.config/nvim
mkdir -p "$fixture/remote/$settings/compact/sub"
echo old > "$fixture/remote/$settings/compact/sub/value"
echo old > "$fixture/remote/$settings/expand"
git -C "$fixture/remote" add -- "$settings/compact/sub/value" "$settings/expand"
git_fixture baseline
printf 'dev:x:%s:%s:Fixture:/home/dev:/bin/bash\n' "$(id -u)" "$(id -g)" > "$fixture/passwd"
extra_mounts=()
run() {
    local -a release_mount=()
    if [[ $distro == kali && -x $fixture/home/kali/.local/bin/starship ]]; then
      release_mount=(--ro-bind "$fixture/disabled" "$(command -v starship)")
    fi
    "$bwrap" --unshare-all --die-with-parent --ro-bind /usr /usr --symlink usr/bin /bin \
      --symlink usr/lib /lib --symlink usr/lib64 /lib64 --ro-bind /etc /etc \
      --ro-bind "$fixture/os-release" /etc/os-release --ro-bind "$fixture/passwd" /etc/passwd \
      --dev /dev --proc /proc --tmpfs /tmp --dir /fixture --bind "$fixture/outside" /fixture/outside --bind "$fixture/home/$distro" /home/dev \
      "${extra_mounts[@]}" "${release_mount[@]}" --dir /tools --ro-bind "$bwrap" /tools/bwrap --ro-bind "$fixture/remote" /remote \
      --chdir /home/dev --clearenv --setenv HOME /home/dev --setenv USER dev \
      --setenv TERM xterm-256color --setenv PATH /home/dev/bin:/tools:/usr/local/bin:/usr/bin:/bin -- "$@" | cat
}
# Inspect the real entry point and every fork in its isolated fixture. Keep
# traces in a separate mount so they cannot become part of a staged checkout.
record_home() {
    local trace=$1
    shift
    local -a extra_mounts=("${extra_mounts[@]}" --bind "$trace" /trace)
    run strace --decode-pids=pidns -ff -yy -s 4096 -o /trace/pid "$@"
}
audit_home() {
    local trace
    trace=$(mktemp -d "$fixture/trace.XXXXXX")
    record_home "$trace" "$@"
    python3 "$root/test/check-home-trace.py" "$trace" "$1"
}
printf initial > "$fixture/outside"
for distro in kali arch; do
  printf 'ID=%s\n' "$distro" > "$fixture/os-release"
  mkdir -p "$fixture/home/$distro"
  run git clone -q --no-local /remote /home/dev/.dotfiles
  if [[ $distro == kali ]]; then
    # Each read-only mount exposes a different part of the account home
    # under another name in the invoking process's mount namespace.
    for shared in "$fixture/home/kali" "$fixture/home" "$fixture/home/kali/.dotfiles/zsh"; do
      extra_mounts=(--ro-bind "$shared" '/fixture/second view')
      for command in install update; do
        if run bash -c 'exec ".dotfiles/$1" --preview 2>&1' _ "$command" > "$fixture/mount-log"; then
          echo "FAIL: $command accepted an external mount alias of the home"; exit 1
        fi
        grep -Fq 'Home files are also mounted at /fixture/second view' "$fixture/mount-log" || {
          cat "$fixture/mount-log" >&2; exit 1
        }
      done
    done
    extra_mounts=()
  fi
  if [[ $distro == kali && -n ${KALI_ZSHRC:-} ]]; then
    cp -- "$KALI_ZSHRC" "$fixture/home/kali/.zshrc"
  fi
  run bash -c 'mkdir -p ~/.cache; echo "export USER_LINE=kept" >> ~/.zshrc'
  if [[ $distro == arch ]]; then
    run git config --global include.path author.inc
    run git config --file author.inc user.name Fixture
    run git config --file author.inc user.signingkey /home/dev/.ssh/fixture.pub
    run bash -c 'mkdir -p ~/.config/git; touch ~/.config/git/allowed_signers'
    run bash -c 'echo local-setting > settings; ln -s settings .localrc; echo old-setting > .localrc.backup; chmod 644 settings .localrc.backup'
  fi
  role=personal-arch; [[ $distro != kali ]] || role=kali-study
  if [[ $distro == arch ]]; then run bash /remote/test/arch-system-update.sh; fi
  if [[ $distro == kali ]]; then
    run bash -c 'mkdir -p ~/.config/dotfiles; printf "profile=work\nai_backend=none\n" > ~/.config/dotfiles/machine.conf'
    run .dotfiles/install --preview > "$fixture/legacy"
    grep -Fxq '[ .. ] Machine role: default' "$fixture/legacy"
    run .dotfiles/setup-system --preview --role kali-study > "$fixture/system"
    grep -Fq 'System packages: curl openssh zsh neovim ripgrep fd fzf zoxide tmux' "$fixture/system"
    run bash /remote/test/system-role.sh
    touch "$fixture/disabled"
    extra_mounts=(--ro-bind "$fixture/disabled" "$(command -v starship)")
    audit_home .dotfiles/install --role kali-study --yes
    run cmp .dotfiles/.localrc.example .localrc
    run bash -c '[[ $(stat -c %a .localrc) == 600 ]]'
    run grep -qx 'export USER_LINE=kept' .zshrc
    if run grep -Fq '# Managed by dotfiles: shell startup' .zshrc; then echo 'FAIL: shell enabled with missing starship'; exit 1; fi
    extra_mounts=()
    # Model the pinned release as the only usable Starship, off the login PATH.
    mkdir -p "$fixture/home/kali/.local/bin"
    cp "$(command -v starship)" "$fixture/home/kali/.local/bin/starship"
    run bash -c '[[ ! -x $(type -P starship) && -x $HOME/.local/bin/starship ]]'
    run bash -c 'printf "profile=work\nai_backend=none\n" > ~/.config/dotfiles/machine.conf'
    if run bash -c '.dotfiles/install --preview >/tmp/redirected'; then
      echo 'FAIL: setup accepted an outside output file'; exit 1
    fi
    run .dotfiles/install --preview --role kali-study > "$fixture/preview"
    grep -Fq '[ .. ] System packages: curl openssh zsh neovim ripgrep fd fzf zoxide tmux' "$fixture/preview"
    if grep -v '^\[ \.\. \] ' "$fixture/preview"; then exit 1; fi
    run bash -c 'printf "kali-study\ny\n\n\nn\n" | script -qec "DOTFILES_UI=plain .dotfiles/install" /dev/null' > "$fixture/menu"
    grep -Fq 'Create an SSH key pair at ~/.ssh/id_ed25519 if missing?' "$fixture/menu"
    grep -Fq 'Run install/update scripts from your private dotfiles checkout?' "$fixture/menu"
    grep -Fq 'Save these choices and apply home changes?' "$fixture/menu"
    grep -Eq 'tmux:.*manual startup' "$fixture/menu"
    grep -Fq 'Setup skipped. No changes applied.' "$fixture/menu"
    run bash -c 'printf "kali-study\n\n\n" | script -qec "DOTFILES_UI=plain bash -p .dotfiles/install" /dev/null' > "$fixture/enter"
    grep -Fq 'Setup skipped. No changes applied.' "$fixture/enter"
    run bash -c '! grep -q ^role= ~/.config/dotfiles/machine.conf'
    run bash -c 'printf "kali-study\n\ny\n" | script -qec "DOTFILES_UI=plain .dotfiles/install" /dev/null' > "$fixture/applied"
    grep -Fq 'Home setup complete.' "$fixture/applied"
    if grep -Fq 'Home setup complete.' "$fixture/menu" "$fixture/preview"; then exit 1; fi
    identity=work
  else
    run bash -c 'mkdir -p ~/.config/dotfiles; printf "profile=personal\n" > ~/.config/dotfiles/machine.conf'
    run env DOTFILES_TEST_DISPOSABLE=1 python3 .dotfiles/test/cancel-setup.py
    # Force a short backup write during publication. The original, saved
    # choices and directory must survive exactly as they were before apply.
    run bash -c 'mkdir -p .config/nvim; head -c 262144 /dev/zero > .config/nvim/init.lua'
    original=$(run sha256sum .config/nvim/init.lua)
    if run bash -c 'ulimit -f 64; trap "" XFSZ; exec .dotfiles/install --yes 2>&1' > "$fixture/short-write"; then
      echo 'FAIL: install reported success after a short write'; exit 1
    fi
    grep -Fq 'File too large' "$fixture/short-write"
    [[ $(run sha256sum .config/nvim/init.lua) == "$original" ]]
    run bash -c '[[ $(< .config/dotfiles/machine.conf) == profile=personal ]]'
    if [[ $(run ls -A .config/nvim) != init.lua ]]; then echo 'FAIL: partial backup remained after failed install'; exit 1; fi
    run mv .config/nvim/init.lua original-init
    run bash -c 'echo home_localrc=no >> .config/dotfiles/machine.conf'
    run bash -c 'printf "\n\ny\nfixture@example.invalid\n" | script -qec "DOTFILES_UI=plain .dotfiles/install" /dev/null' > "$fixture/arch-install"
    run bash -c '! grep -q "^home_localrc=" .config/dotfiles/machine.conf'
    run bash -c '[[ -L .localrc && $(<settings) == local-setting && $(<.localrc.backup) == old-setting && $(stat -c %a settings) == 600 && $(stat -c %a .localrc.backup) == 600 ]]'
    run bash -c '[[ $(git config --global --get user.email) == fixture@example.invalid ]]'
    grep -Fq 'Preparing your Git aliases and defaults...' "$fixture/arch-install"
    grep -Fq 'Applying changes to your home directory...' "$fixture/arch-install"
    identity=personal
    run bash -c '[[ -n $(find ~/.config/opencode -type l -print -quit) ]]'
  fi
  audit_home .dotfiles/install --yes
  run .dotfiles/install --yes | tail -1 | grep -Fx '[ OK ] Home setup complete. Everything was already up to date.'
  run .dotfiles/install --preview > "$fixture/saved"
  grep -Fxq "[ .. ] Machine role: $role" "$fixture/saved"
  run grep -qx "role=$role" .config/dotfiles/machine.conf
  run grep -qx "profile=$identity" .config/dotfiles/machine.conf
  if [[ $distro == arch ]]; then
    run bash -c '[[ $(git config --global --includes user.name) == Fixture ]] && ! git config --global --no-includes --get user.name'
    run bash -c '[[ $(git config --global commit.gpgsign) == true && $(git config --global tag.gpgsign) == true ]]'
    run bash -c '[[ $(git config --global gpg.ssh.allowedSignersFile) == "~/.config/git/allowed_signers" ]]'
  fi
done
printf "\nbindkey '^Xq' backward-word\n" >> "$fixture/remote/zsh/base_keybinds.zsh"
git -C "$fixture/remote" rm -q -- "$settings/expand" "$settings/compact/sub/value"
mkdir -p "$fixture/remote/$settings/expand/sub"
echo expanded > "$fixture/remote/$settings/expand/sub/value"
echo compacted > "$fixture/remote/$settings/compact"
git -C "$fixture/remote" add -- zsh/base_keybinds.zsh "$settings/expand/sub/value" "$settings/compact"
git_fixture binding
for distro in kali arch; do
  printf 'ID=%s\n' "$distro" > "$fixture/os-release"
  before=$(run git -C .dotfiles rev-parse HEAD)
  if [[ $distro == arch ]]; then
    run bash -c 'echo mine > .config/nvim/compact/local'
    if run .dotfiles/update --yes; then echo 'FAIL: replaced a config directory containing a user file'; exit 1; fi
    run grep -Fxq mine .config/nvim/compact/local
    run grep -Fxq old .config/nvim/compact/sub/value
    [[ $(run git -C .dotfiles rev-parse HEAD) == "$before" ]]
    run mv .config/nvim/compact/local saved-local
  else
    run bash -c 'echo mine > .dotfiles/.config/nvim/compact/local; echo /.config/nvim/compact/local >> .dotfiles/.git/info/exclude'
    if run .dotfiles/update --yes; then echo 'FAIL: discarded an ignored checkout file'; exit 1; fi
    run grep -Fxq mine .dotfiles/.config/nvim/compact/local
    run mv .dotfiles/.config/nvim/compact/local saved-local
    # Fail a tracked file replacement after the old directories have been
    # removed. A retry must see the original tree and fast-forward cleanly.
    run chmod u-w .dotfiles/zsh
    if run .dotfiles/update --yes; then echo 'FAIL: update succeeded in a read-only directory'; exit 1; fi
    run chmod u+w .dotfiles/zsh
    [[ $(run git -C .dotfiles rev-parse HEAD) == "$before" ]]
    run grep -Fxq old ".dotfiles/$settings/expand"
    run grep -Fxq old ".dotfiles/$settings/compact/sub/value"
    run git -C .dotfiles diff --quiet "$before"
    run bash -c 'echo home_localrc=no >> .config/dotfiles/machine.conf; echo user-setting > .localrc; echo earlier-setting > .localrc.backup; chmod 644 .localrc .localrc.backup'
  fi
  audit_home .dotfiles/update --yes
  run bash -c '! grep -q "^home_localrc=" .config/dotfiles/machine.conf'
  if [[ $distro == kali ]]; then
    run bash -c '[[ $(<.localrc) == user-setting && $(<.localrc.backup) == earlier-setting && $(stat -c %a .localrc) == 600 && $(stat -c %a .localrc.backup) == 600 ]]'
  fi
  run .dotfiles/update --yes
  run bash -c '[[ $(git -C ~/.dotfiles rev-parse HEAD) == $(git -C /remote rev-parse HEAD) ]]'
  run grep -Fxq expanded ".dotfiles/$settings/expand/sub/value"
  run grep -Fxq compacted ".dotfiles/$settings/compact"
  if [[ $distro == arch ]]; then
    run test -L "$settings/expand/sub/value"
    run grep -Fxq expanded "$settings/expand/sub/value"
    run test -L "$settings/compact"
    run grep -Fxq compacted "$settings/compact"
  fi
  # On Arch the first pane of the real tmux session runs the checks. On Kali
  # type the same command directly at the SSH-style login shell's prompt.
  run bash -c 'cat > "$HOME/check-shell.zsh"' <<'ZSH'
{
  print -r -- "user=$USER_LINE"
  bindkey '^Xq'
  [[ $PROMPT == *starship* && $STARSHIP_CONFIG == "$HOME/.dotfiles/zsh/starship/starship.toml" ]] && print prompt-ready
  if [[ -n $TMUX ]]; then tmux display-message -p 'tmux-session=#{session_name}'
  elif ! tmux has-session 2>/dev/null; then print plain-ssh; fi
} > "$HOME/terminal-result"
ZSH
  if [[ $distro == arch ]]; then
    run bash -c 'cat > "$HOME/.tmux.conf"' <<'TMUX'
set -g default-command "exec zsh -ic 'source ~/check-shell.zsh'"
TMUX
    run env SSH_TTY=/dev/pts/fixture timeout 30 script -qec 'stty rows 30 cols 100; exec zsh -lic "exit 0"' /dev/null </dev/null > "$fixture/terminal"
    run grep -Fxq 'tmux-session=main' terminal-result
  else
    if [[ -n ${KALI_ZSHRC:-} ]]; then
      # Exercise the compinit question seen on hosted Ubuntu with Kali's
      # shipped startup file and one empty, world-writable completion folder.
      run mkdir -m 777 fixture-completions
      run tee .zshenv > /dev/null <<'ZSHENV'
fpath=("$HOME/fixture-completions" $fpath)
ZSHENV
    fi
    run env SSH_TTY=/dev/pts/fixture timeout 30 python3 /remote/test/kali-login.py </dev/null > "$fixture/terminal" || {
      cat "$fixture/terminal" >&2; exit 1
    }
    if [[ -n ${KALI_ZSHRC:-} ]]; then grep -Fq 'abort compinit [n]?' "$fixture/terminal"; fi
    run grep -Fxq plain-ssh terminal-result || { cat "$fixture/terminal" >&2; exit 1; }
  fi
  run grep -Fxq 'user=kept' terminal-result
  run grep -q 'Xq.*backward-word' terminal-result
  run grep -Fxq prompt-ready terminal-result
  if [[ $distro == kali ]]; then
    run bash -c 'mkdir -p ~/.dotfiles-private; cp /remote/test/fixtures/private-install ~/.dotfiles-private/install; chmod +x ~/.dotfiles-private/install'
    # The control and the hook use the exact same writable external file.
    run bash -c 'printf control > /fixture/outside'
    trace=$(mktemp -d "$fixture/hook.XXXXXX")
    record_home "$trace" .dotfiles/install --private-hook --yes
    run test -f hook-output
    run bash -c '[[ $(<.localrc.hook-backup) == "saved by hook" && $(stat -c %a .localrc) == 600 && $(stat -c %a .localrc.hook-backup) == 600 ]]'
    grep -Eq 'openat.*"/fixture/outside".*O_WRONLY.*= -1 EROFS' "$trace"/pid.*
    if python3 "$root/test/check-home-trace.py" "$trace" .dotfiles/install 2> "$fixture/diagnostic"; then
      echo 'FAIL: audit accepted the ignored outside write'; exit 1
    fi
    grep -Fxq 'Home trace rejected: outside write: /fixture/outside' "$fixture/diagnostic"
    # Drop a recorded child from an otherwise valid run. An incomplete
    # recording must fail independently of the hook's exit status.
    child=$(grep -l '"/fixture/outside".*O_WRONLY' "$trace"/pid.* | head -1)
    mv "$child" "$trace/missing-child"
    if python3 "$root/test/check-home-trace.py" "$trace" .dotfiles/install 2> "$fixture/diagnostic"; then
      echo 'FAIL: audit accepted an incomplete process tree'; exit 1
    fi
    grep -Fq 'missing or duplicate child trace' "$fixture/diagnostic"
    echo 'PASS: audit rejected an ignored outside write and an incomplete trace'
    [[ $(cat "$fixture/outside") == control ]]
    run bash -c 'cp ~/.config/dotfiles/machine.conf ~/before; printf "\nn\n" | script -qec "DOTFILES_UI=plain .dotfiles/install --forget-answers" /dev/null; cmp ~/before ~/.config/dotfiles/machine.conf' > "$fixture/reset"
    run .dotfiles/install --no-private-hook --role default --yes
    run test -L .config/nvim/init.lua
    run bash -c 'mkdir -p ~/.config/ghostty; echo mine > ~/.config/ghostty/user-owned; .dotfiles/install --role kali-study --yes; test -L ~/.config/nvim/init.lua && test ! -L ~/.config/ghostty/config && grep -qx mine ~/.config/ghostty/user-owned'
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

# Advance the public remote again. The incoming private hook needs a file
# available only at this new public revision.
distro=kali
echo ID=kali > "$fixture/os-release"
echo public-v2 > "$fixture/remote/fixture-public"
git -C "$fixture/remote" add -- fixture-public
git_fixture 'Public input for private hook'
run bash /remote/test/private-update.sh

# The running updater must understand the Bash response from a different
# revision. This fixture emits the frozen v1 record independently of the
# current producer, including empty action and config selections.
publish_plan() {
  cat > "$fixture/remote/lib/install-home.sh" <<PLAN
#!/usr/bin/env bash
printf 'Cross-revision selection\n\0'
printf '%s\0' '$1' '$2' zsh/profiles/kali-study.zsh 1 0 0 '' '' 'home_ssh_key=no home_private_hook=no'
PLAN
  git -C "$fixture/remote" add -- lib/install-home.sh
  git_fixture "Plan for $1/$2"
}
publish_plan kali-study work
run .dotfiles/update --yes > "$fixture/compatible"
grep -Fxq '[ .. ] Cross-revision selection' "$fixture/compatible"
before=$(run git -C .dotfiles rev-parse HEAD)
[[ $before == "$(git -C "$fixture/remote" rev-parse HEAD)" ]]
run cp .config/dotfiles/machine.conf before-incompatible
publish_plan work kali-study
if run bash -c 'exec .dotfiles/update --yes 2>&1' > "$fixture/incompatible"; then
  echo 'FAIL: updater accepted swapped role and identity fields'; exit 1
fi
grep -Fq 'Incompatible home plan' "$fixture/incompatible"
[[ $(run git -C .dotfiles rev-parse HEAD) == "$before" ]]
run cmp before-incompatible .config/dotfiles/machine.conf
echo 'PASS: cross-revision home plan and incompatible update refusal'
