#!/usr/bin/env bash
# Synthetic repositories and home only. Exercise the Git and opt-in hook path.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd -P)
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
fixture=$(cd "$fixture" && pwd -P)
home="$fixture/home"
source_repo="$fixture/source"
hook_repo="$fixture/hook"
mkdir -p "$home" "$source_repo/lib" "$hook_repo"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
cp "$root/lib/"{io_handlers,secure_localrc,run_private_hook}.sh "$source_repo/lib/"
cp "$root/.localrc.example" "$source_repo/"
cat > "$hook_repo/install" <<'HOOK'
#!/usr/bin/env bash
set -eu
git -C "$DOTFILES" rev-parse --verify HEAD >/dev/null
printf 'scratch\n' > "$HOME/hook-output"
if (printf probe > "$HOME/../fixture-direct-write") 2>/dev/null; then
  echo 'hook can write the destination home' >&2
  exit 1
fi
echo 'fixture hook ran'
HOOK
chmod +x "$hook_repo/install"
commit_fixture() {
  local repo=$1
  shift
  git -C "$repo" init -q
  git -C "$repo" add -- "$@"
  git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid \
    -c commit.gpgsign=false commit -qm fixture
}
commit_fixture "$source_repo" .localrc.example lib/io_handlers.sh lib/secure_localrc.sh lib/run_private_hook.sh
commit_fixture "$hook_repo" install

apply() { python3 -IB "$root/test/prototypes/staged-localrc.py" "$home" "$source_repo" "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

apply "$hook_repo" > "$fixture/log"
grep -q 'fixture hook ran' "$fixture/log" || fail 'opt-in hook was skipped'
[[ ! -e "$home/.dotfiles" && ! -e "$home/hook-output" ]] || fail 'Git or hook output escaped the disposable copy'
cmp "$source_repo/.localrc.example" "$home/.localrc" || fail 'approved localrc was not applied'

# A repeat install preserves user edits and the file's metadata.
fingerprint() {
  python3 -IB - "$1" <<'PY'
import os, sys
s = os.stat(sys.argv[1])
print(s.st_dev, s.st_ino, s.st_mode, s.st_nlink, s.st_ctime_ns, s.st_mtime_ns)
PY
}
printf 'user setting\n' > "$home/.localrc"
before=$(fingerprint "$home/.localrc")
apply > "$fixture/log" || fail 'repeat apply rejected an existing private localrc'
[[ $(fingerprint "$home/.localrc") == "$before" && $(cat "$home/.localrc") == 'user setting' ]] || fail 'repeat apply modified user configuration'

# A shared file must keep its contents, permissions and link metadata.
rm -- "$home/.localrc"
printf 'outside fixture\n' > "$fixture/shared"
chmod 644 "$fixture/shared"
ln "$fixture/shared" "$home/.localrc"
before=$(fingerprint "$fixture/shared")
if apply "$hook_repo" > "$fixture/log" 2>&1; then fail 'accepted a hard-linked target'; fi
grep -Fq 'hard-linked .localrc' "$fixture/log" || fail 'missing hard-link refusal'
[[ $(fingerprint "$fixture/shared") == "$before" && $(cat "$fixture/shared") == 'outside fixture' ]] || fail 'shared file changed'
rm -- "$home/.localrc"
ln -s "$fixture/shared" "$home/.localrc"
before=$(fingerprint "$fixture/shared")
if apply > "$fixture/log" 2>&1; then fail 'accepted a symlink target'; fi
grep -Fq 'non-regular .localrc' "$fixture/log" || fail 'missing symlink refusal'
[[ -L "$home/.localrc" && $(fingerprint "$fixture/shared") == "$before" ]] || fail 'changed symlink target'
rm -- "$home/.localrc"

# Git or hook failure and unapproved content cannot start the apply step.
printf 'exit 9\n' >> "$hook_repo/install"
commit_fixture "$hook_repo" install
if apply "$hook_repo" > "$fixture/log" 2>&1; then fail 'ignored failed hook'; fi
[[ -z $(ls -A "$home") ]] || fail 'failed hook left output behind'

cat > "$hook_repo/install" <<'HOOK'
#!/usr/bin/env bash
printf 'changed by fixture hook\n' > "$HOME/.localrc"
HOOK
commit_fixture "$hook_repo" install
if apply "$hook_repo" > "$fixture/log" 2>&1; then fail 'accepted an unapproved proposal'; fi
grep -Fq 'differs from the approved template' "$fixture/log" || fail 'missing validation error'
[[ -z $(ls -A "$home") ]] || fail 'rejected proposal left output behind'
apply > "$fixture/log" || fail 'retry without the optional hook failed'
cmp "$source_repo/.localrc.example" "$home/.localrc" || fail 'retry did not publish approved contents'
python3 -IB - "$home/.localrc" <<'PY'
import os, stat, sys
assert stat.S_IMODE(os.stat(sys.argv[1]).st_mode) == 0o600
PY
echo 'PASS: staged Git and hook, private create, repeat apply, shared-file refusal and failed-stage cleanup'
rm -- "$home/.localrc"
apply > "$fixture/first" & first=$!
apply > "$fixture/second" & second=$!
wait "$first" || fail 'first concurrent apply failed'
wait "$second" || fail 'second concurrent apply failed'
[[ $(ls -A "$home") == .localrc ]] || fail 'concurrent runs left scratch files'
cmp "$source_repo/.localrc.example" "$home/.localrc" || fail 'concurrent apply published incomplete content'
echo 'PASS: concurrent publishers converged on one complete file'
