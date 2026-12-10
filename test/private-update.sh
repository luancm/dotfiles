#!/usr/bin/env bash
# Invoked inside profile-roundtrip's disposable Kali home, one public revision behind.
set -euo pipefail
cd "$HOME"
export DOTFILES_PRIVATE="$HOME/study-private"
remote="$HOME/private-origin"
git init -q "$remote"
git -C "$remote" config user.name Fixture
git -C "$remote" config user.email fixture@example.invalid
git -C "$remote" config commit.gpgsign false
echo private-v1 > "$remote/value"
git -C "$remote" add -- value
git -C "$remote" commit -qm baseline
git clone -q --no-local "$remote" "$DOTFILES_PRIVATE"
public_before=$(git -C .dotfiles rev-parse HEAD)
private_before=$(git -C "$DOTFILES_PRIVATE" rev-parse HEAD)
.dotfiles/install --private-hook --yes

# Only the incoming private commit has an update hook. Read both spellings
# of each checkout and export links using all the forms a real hook can use.
cat > "$remote/update" <<'HOOK'
#!/usr/bin/env bash
set -eu
cmp "$DOTFILES/fixture-public" "$HOME/.dotfiles/fixture-public"
cmp "$DOTFILES_PRIVATE/value" "$HOME/.dotfiles-private/value"
cat "$DOTFILES/fixture-public" "$DOTFILES_PRIVATE/value" > "$HOME/hook-revisions"
ln -s "$DOTFILES/fixture-public" "$HOME/public-link"
ln -s "$DOTFILES_PRIVATE/value" "$HOME/private-link"
ln -s "$HOME/.dotfiles-private/value" "$HOME/private-alias-link"
ln -s .dotfiles/fixture-public "$HOME/relative-public-link"
if [[ -f $DOTFILES_PRIVATE/fail-hook ]]; then
    echo 'Fixture hook requested failure' >&2
    exit 1
fi
HOOK
chmod +x "$remote/update"
touch "$remote/fail-hook"
echo private-v2 > "$remote/value"
git -C "$remote" add -- value update fail-hook
git -C "$remote" commit -qm 'Add update hook'
.dotfiles/update --preview
[[ $(git -C .dotfiles rev-parse HEAD) == "$public_before" ]]
[[ $(git -C "$DOTFILES_PRIVATE" rev-parse HEAD) == "$private_before" ]]
if .dotfiles/update --yes > hook-log 2>&1; then
    echo 'FAIL: update accepted a failed private hook'; exit 1
fi
grep -Fxq '[ .. ] Running your private update script...' hook-log
if grep -Fq 'Home update complete.' hook-log; then exit 1; fi
grep -Fq 'Fixture hook requested failure' hook-log
grep -Fxq '[FAIL] Home setup stopped: Private update script failed (exit status 1).' hook-log
[[ $(git -C .dotfiles rev-parse HEAD) == "$public_before" && ! -e .dotfiles/fixture-public ]]
[[ $(git -C "$DOTFILES_PRIVATE" rev-parse HEAD) == "$private_before" && ! -e $DOTFILES_PRIVATE/update ]]
[[ ! -e hook-revisions && ! -L private-link ]]

git -C "$remote" rm -q -- fail-hook
git -C "$remote" commit -qm 'Allow update'
for _ in 1 2; do
    .dotfiles/update --yes | tail -1 | grep -F '[ OK ] Home update complete.'
    [[ $(git -C .dotfiles rev-parse HEAD) == "$(git -C /remote rev-parse HEAD)" ]]
    [[ $(git -C "$DOTFILES_PRIVATE" rev-parse HEAD) == "$(git -C "$remote" rev-parse HEAD)" ]]
    printf 'public-v2\nprivate-v2\n' | cmp - hook-revisions
    [[ $(readlink public-link) == "$HOME/.dotfiles/fixture-public" ]]
    [[ $(readlink private-link) == "$DOTFILES_PRIVATE/value" && $(readlink private-alias-link) == "$DOTFILES_PRIVATE/value" ]]
    [[ $(readlink relative-public-link) == .dotfiles/fixture-public ]]
    grep -Fxq public-v2 relative-public-link
    grep -Fxq private-v2 private-link
done
.dotfiles/install --no-private-hook --yes
echo private-v3 > "$remote/value"
git -C "$remote" commit -qam 'Private change after opting out'
.dotfiles/update --yes
grep -Fxq private-v2 "$DOTFILES_PRIVATE/value"
echo 'PASS: both incoming revisions reach the hook, permanent links survive, and opt-out skips the private pull'
