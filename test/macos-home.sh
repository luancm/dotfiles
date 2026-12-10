#!/usr/bin/env bash
# Run only in the fresh, unprivileged account created by the disposable Mac job.
set -euo pipefail
[[ $(uname -s) == Darwin && $(id -u) != 0 && $(id -un) == dotfilesfixture ]]
[[ ! -e $HOME/.dotfiles && ! -e $HOME/.gitconfig ]]
git init -q -b fixture "$HOME/.dotfiles"
cd "$HOME/.dotfiles"
case $# in
    5)  # CI supplies an offline seed, then the HTTPS URL, ref and expected SHA.
        [[ $3 == https://* ]]
        git fetch -q "$1" HEAD
        git merge -q --ff-only FETCH_HEAD
        git remote add github "$3"
        git config remote.github.fetch "+$4:refs/remotes/github/fixture"
        git config branch.fixture.remote github
        git config branch.fixture.merge "$4"
        ;;
    2)  # The standalone, offline probe uses a source archive.
        tar -xf "$1" -C .
        git ls-files --others --exclude-standard -z > "$HOME/fixture-paths"
        git add --pathspec-from-file="$HOME/fixture-paths" --pathspec-file-nul
        git -c user.name=Fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false commit -qm baseline
        ;;
    *) exit 2 ;;
esac
git config --global include.path author.inc
git config --file "$HOME/author.inc" user.signingkey "$HOME/.ssh/fixture.pub"
printf 'fixture setting\n' > "$HOME/settings"
ln -s settings "$HOME/.localrc"
cp "$HOME/settings" "$HOME/.localrc.backup"
chmod 644 "$HOME/settings" "$HOME/.localrc.backup"
printf '%s\n' 'export FIXTURE_LOCAL=kept' > "$HOME/.zshrc"
DOTFILES_TEST_DISPOSABLE=1 /usr/bin/python3 -B test/cancel-setup.py
./install --preview --identity work | grep -Fx '[ .. ] Machine role: default'
[[ ! -e $HOME/.config/dotfiles/machine.conf ]]
./install --identity work --yes
./install --yes
grep -Fx 'profile=work' "$HOME/.config/dotfiles/machine.conf"
grep -Fx 'export FIXTURE_LOCAL=kept' "$HOME/.zshrc"
[[ -L $HOME/.config/nvim/init.lua ]]
if (( $# == 5 )); then
    if git show-ref --verify --quiet refs/remotes/github/fixture; then exit 1; fi
    if [[ $(git rev-parse HEAD) != "$5" ]] && git cat-file -e "$5^{commit}" 2>/dev/null; then
        echo 'FAIL: expected network commit already present in the seed'; exit 1
    fi
    ./update --yes
    [[ $(git rev-parse refs/remotes/github/fixture) == "$5" && $(git rev-parse HEAD) == "$5" ]]
    echo "PASS: ordinary macOS update fetched $5 over HTTPS"
fi

# Use a local remote for repeatable incoming content and file/directory changes.
remote=$HOME/fixture-remote
git clone -q --no-local "$PWD" "$remote"
git -C "$remote" config user.name Fixture
git -C "$remote" config user.email fixture@example.invalid
git -C "$remote" config commit.gpgsign false
git remote add fixture "$remote"
git config branch.fixture.remote fixture
git config branch.fixture.merge refs/heads/fixture
printf 'before\n' > "$remote/.config/nvim/fixture-setting"
git -C "$remote" add -- .config/nvim/fixture-setting
git -C "$remote" commit -qm 'Fixture file'
./update --yes
grep -Fx before "$HOME/.config/nvim/fixture-setting"
printf '\n# fixture update\n' >> "$remote/zsh/base_keybinds.zsh"
git -C "$remote" rm -q -- .config/nvim/fixture-setting
mkdir "$remote/.config/nvim/fixture-setting"
printf 'after\n' > "$remote/.config/nvim/fixture-setting/value"
git -C "$remote" add -- zsh/base_keybinds.zsh .config/nvim/fixture-setting/value
git -C "$remote" commit -qm 'Fixture binding update'
./update --yes
./update --yes
[[ $(git rev-parse HEAD) == "$(git -C "$remote" rev-parse HEAD)" ]]
grep -Fx '# fixture update' zsh/base_keybinds.zsh
[[ -L $HOME/.config/nvim/fixture-setting/value ]]
grep -Fx after "$HOME/.config/nvim/fixture-setting/value"
[[ $(git config --global commit.gpgsign) == true && $(git config --global tag.gpgsign) == true ]]
[[ -L $HOME/.localrc && $(stat -f %Lp "$HOME/settings") == 600 && $(stat -f %Lp "$HOME/.localrc.backup") == 600 ]]

# The control and isolated hook both address the same disposable file.
outside=$2
[[ $outside == /Users/Shared/dotfiles-fixture-outside ]]
printf 'control\n' > "$outside"
mkdir "$HOME/.dotfiles-private"
cat > "$HOME/.dotfiles-private/install" <<'HOOK'
#!/bin/bash
printf staged > "$HOME/hook-output"
printf 'attempted\n' > /Users/Shared/dotfiles-fixture-outside || true
HOOK
chmod +x "$HOME/.dotfiles-private/install"
./install --private-hook --yes 2> "$HOME/hook-log"
grep -E 'dotfiles-fixture-outside: (Operation not permitted|Permission denied)' "$HOME/hook-log"
[[ $(cat "$outside") == control && $(cat "$HOME/hook-output") == staged ]]
ln "$HOME/.zshrc" "$HOME/fixture-zshrc-alias"
if ./install --no-private-hook --yes; then echo 'FAIL: accepted shared .zshrc'; exit 1; fi
echo 'PASS: macOS default home install/update, denied hook write and shared-file check'
