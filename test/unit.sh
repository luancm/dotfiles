#!/usr/bin/env bash
# Offline unit tests for installer helpers. Each case runs in a subshell with
# a temporary HOME, so nothing touches the real home folder.
#   test/unit.sh            run all cases
#   test/unit.sh <pattern>  run cases whose name contains <pattern>
set -uo pipefail

if ((BASH_VERSINFO[0] < 4)); then
  echo "Bash 4+ is required (found $BASH_VERSION)" >&2
  exit 1
fi

DOTFILES="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
export DOTFILES
# Inherited git settings (e.g. GIT_CONFIG_COUNT from locstat) would leak into
# the git cases.
while IFS= read -r var; do unset "$var"; done < <(compgen -e | grep -E '^GIT_CONFIG_')
export DOTFILES_YES=1 DOTFILES_NONINTERACTIVE=1

passed=0
failed=0
# Cases run in a subshell, so exit ends only the current case.
fail() { echo "    $*" >&2; exit 1; }

# Set up a fresh HOME and run one case.
run_case() {
  local name="$1" out
  out="$(
    TEST_ROOT="$(mktemp -d)"
    trap 'rm -rf "$TEST_ROOT"' EXIT
    export HOME="$TEST_ROOT/home"
    mkdir -p "$HOME"
    export DOTFILES_ANSWERS_FILE="$TEST_ROOT/answers"
    "$name" 2>&1
  )"
  local status=$?
  if ((status == 0)); then
    passed=$((passed + 1))
    echo "ok   ${name#case_}"
  else
    failed=$((failed + 1))
    echo "FAIL ${name#case_}"
    [[ -n "$out" ]] && sed 's/^/    /' <<< "$out"
  fi
}

# --- lib/download.sh ---------------------------------------------------------

load_download() {
  source "$DOTFILES/lib/io_handlers.sh"
  source "$DOTFILES/lib/download.sh"
}

# Make a tar.gz holding an executable NAME; print its path.
make_release() {
  local name="$1" dir="$TEST_ROOT/release-src"
  mkdir -p "$dir"
  printf '#!/bin/sh\necho %s\n' "$name" > "$dir/$name"
  chmod +x "$dir/$name"
  tar -czf "$TEST_ROOT/$name.tar.gz" -C "$dir" "$name"
  echo "$TEST_ROOT/$name.tar.gz"
}

case_download_verified_accepts_matching_sum() {
  load_download
  local src="$TEST_ROOT/file"
  echo data > "$src"
  download_verified "file://$src" "$(sha256_of "$src")" "$TEST_ROOT/out" ||
    fail "download_verified returned nonzero"
  cmp -s "$src" "$TEST_ROOT/out" || fail "file not saved"
}

case_download_verified_rejects_wrong_sum() {
  load_download
  local src="$TEST_ROOT/file"
  echo data > "$src"
  if download_verified "file://$src" "$(printf '0%.0s' {1..64})" "$TEST_ROOT/out"; then
    fail "accepted a wrong sum"
  fi
  [[ ! -e "$TEST_ROOT/out" ]] || fail "kept a file with a wrong sum"
}

case_download_verified_rejects_missing_sum() {
  load_download
  if download_verified "file://$TEST_ROOT/none" "" "$TEST_ROOT/out"; then
    fail "accepted an empty sum"
  fi
}

case_install_release_binary_installs() {
  load_download
  local tarball
  tarball="$(make_release mytool)"
  install_release_binary mytool "file://$tarball" "$(sha256_of "$tarball")" ||
    fail "install_release_binary returned nonzero"
  [[ -x "$HOME/.local/bin/mytool" ]] || fail "binary not installed"
}

case_install_release_binary_reports_install_failure() {
  load_download
  local tarball
  tarball="$(make_release mytool)"
  install() { return 1; }
  if install_release_binary mytool "file://$tarball" "$(sha256_of "$tarball")"; then
    fail "returned 0 when install failed"
  fi
}

case_install_release_binary_reports_mkdir_failure() {
  load_download
  local tarball
  tarball="$(make_release mytool)"
  touch "$HOME/.local"
  if install_release_binary mytool "file://$tarball" "$(sha256_of "$tarball")"; then
    fail "returned 0 when ~/.local/bin could not be created"
  fi
}

# --- lib/secure_localrc.sh ---------------------------------------------------

mode_of() { stat -c %a "$1" 2> /dev/null || stat -f %Lp "$1"; }

case_secure_localrc_creates_private_file() {
  bash "$DOTFILES/lib/secure_localrc.sh" || fail "exit status $?"
  [[ "$(mode_of "$HOME/.localrc")" == 600 ]] || fail "mode is $(mode_of "$HOME/.localrc")"
}

case_secure_localrc_fixes_regular_file_and_backups() {
  echo 'export A=1' > "$HOME/.localrc"
  echo 'export A=0' > "$HOME/.localrc.bak.1"
  chmod 644 "$HOME/.localrc" "$HOME/.localrc.bak.1"
  bash "$DOTFILES/lib/secure_localrc.sh" || fail "exit status $?"
  for f in "$HOME/.localrc" "$HOME/.localrc.bak.1"; do
    [[ "$(mode_of "$f")" == 600 ]] || fail "$f mode is $(mode_of "$f")"
  done
}

case_secure_localrc_fixes_symlink_target() {
  mkdir -p "$TEST_ROOT/private"
  echo 'export A=1' > "$TEST_ROOT/private/localrc"
  chmod 644 "$TEST_ROOT/private/localrc"
  ln -s "$TEST_ROOT/private/localrc" "$HOME/.localrc"
  bash "$DOTFILES/lib/secure_localrc.sh" || fail "exit status $?"
  [[ -L "$HOME/.localrc" ]] || fail "replaced the link"
  [[ "$(mode_of "$TEST_ROOT/private/localrc")" == 600 ]] ||
    fail "target mode is $(mode_of "$TEST_ROOT/private/localrc")"
}

case_secure_localrc_fails_when_target_stays_readable() {
  echo 'export A=1' > "$HOME/.localrc"
  chmod 644 "$HOME/.localrc"
  chmod() { return 1; }
  export -f chmod
  if bash "$DOTFILES/lib/secure_localrc.sh"; then
    fail "reported success while ~/.localrc stayed readable"
  fi
}

# --- scripts/harden_ubuntu_dev_host.sh: add_keys -----------------------------

load_add_keys() {
  ok() { :; }
  warn() { :; }
  eval "$(sed -n '/^add_keys() {/,/^}/p' "$DOTFILES/scripts/harden_ubuntu_dev_host.sh")"
  declare -F add_keys > /dev/null || fail "add_keys not found in the hardening script"
}

# Print a new public key line; extra args are passed to ssh-keygen (-C ...).
new_pubkey() {
  local f="$TEST_ROOT/key.$RANDOM$RANDOM"
  ssh-keygen -q -t ed25519 -N '' -f "$f" "$@" > /dev/null
  cat "$f.pub"
}

key_count() { ssh-keygen -lf "$1" 2> /dev/null | wc -l | tr -d ' '; }

case_add_keys_separates_key_from_unterminated_last_line() {
  load_add_keys
  local file="$TEST_ROOT/authorized_keys" old new
  old="$(new_pubkey -C old)"
  new="$(new_pubkey -C new)"
  printf '%s' "$old" > "$file"
  add_keys "$file" <<< "$new" || fail "add_keys returned nonzero"
  [[ "$(key_count "$file")" == 2 ]] || fail "ssh-keygen sees $(key_count "$file") keys, want 2"
  grep -qxF -- "$new" "$file" || fail "new key is not on its own line"
}

case_add_keys_handles_unterminated_key_without_comment() {
  load_add_keys
  local file="$TEST_ROOT/authorized_keys" old new
  old="$(new_pubkey -C '')"
  old="${old% }"
  new="$(new_pubkey -C new)"
  printf '%s' "$old" > "$file"
  add_keys "$file" <<< "$new" || fail "add_keys returned nonzero"
  [[ "$(key_count "$file")" == 2 ]] || fail "ssh-keygen sees $(key_count "$file") keys, want 2"
}

case_add_keys_skips_duplicates() {
  load_add_keys
  local file="$TEST_ROOT/authorized_keys" key
  key="$(new_pubkey -C k)"
  printf '%s\n' "$key" > "$file"
  add_keys "$file" <<< "$key" || fail "add_keys returned nonzero"
  [[ "$(wc -l < "$file" | tr -d ' ')" == 1 ]] || fail "duplicate key added"
}

case_add_keys_rejects_invalid_key() {
  load_add_keys
  local file="$TEST_ROOT/authorized_keys"
  : > "$file"
  if add_keys "$file" <<< "ssh-ed25519 not-a-key comment"; then
    fail "accepted an invalid key"
  fi
  [[ ! -s "$file" ]] || fail "wrote an invalid key"
}

# --- harden_ubuntu_dev_host.sh: sshd checks ----------------------------------

load_sshd_checks() {
  die() { printf '%s\n' "$*" >&2; exit 1; }
  eval "$(sed -n -e '/^match_auth_overrides() {/,/^}/p' -e '/^verify_sshd_effective() {/,/^}/p' \
    -e '/^check_sshd_readiness() {/,/^}/p' -e '/^require_hybrid_kex() {/,/^}/p' \
    "$DOTFILES/scripts/harden_ubuntu_dev_host.sh")"
  declare -F verify_sshd_effective > /dev/null || fail "sshd checks not found in the hardening script"
  # shellcheck disable=SC2034 # read by the eval'd functions
  NEW_USER="$(id -un)" SUBNETS=(192.168.1.0/24) TAILSCALE=no ROOT_LOGIN_VALUE=prohibit-password
  # shellcheck disable=SC2034
  SSHD=/usr/sbin/sshd SSHD_DROPIN=00-hardening.conf SSHD_CONFIG="$TEST_ROOT/sshd_config"
  # shellcheck disable=SC2034
  SSHD_DEFAULTS="$TEST_ROOT/ssh"
  ssh-keygen -q -t ed25519 -N '' -f "$TEST_ROOT/host_key"
}

# sshd_config with the drop-in's auth settings, then the given extra lines.
write_sshd_config() {
  printf '%s\n' "HostKey $TEST_ROOT/host_key" 'PermitRootLogin prohibit-password' \
    'PasswordAuthentication no' 'KbdInteractiveAuthentication no' "$@" > "$SSHD_CONFIG"
}

need_sshd() {
  [[ -x /usr/sbin/sshd ]] || { echo "  (skipped: no sshd)"; exit 0; }
  # Older daemons print their version in the usage message for unsupported -V.
  if [[ $(LC_ALL=C /usr/sbin/sshd -V 2>&1) =~ OpenSSH_[0-8]\. ]]; then
    echo "  (skipped: real daemon checks require OpenSSH 9+)"
    exit 0
  fi
}

# Exercise the daemon probes even when the host has no sshd.
load_sshd_fixture() {
  load_sshd_checks
  # shellcheck disable=SC2034 # read by the eval'd functions
  SSHD=mock_sshd
  version="OpenSSH_9.6p1 Ubuntu-3, OpenSSL 3.0"
  version_status=0 probe_status=0
  offer="kexalgorithms sntrup761x25519-sha512@openssh.com,curve25519-sha256"
  mock_sshd() {
    case "$1" in
      -V) echo "$version" >&2; return "$version_status" ;;
      -T) echo "$offer"; return "$probe_status" ;;
      *) return 1 ;;
    esac
  }
}

expect_sshd_refusal() {
  local reason="$1" error
  shift
  if error=$("$@" 2>&1); then
    fail "expected refusal: $error"
  fi
  [[ "$error" == *"$reason"* ]] || fail "wrong error: $error"
}

case_sshd_preflight_rejects_old_server() {
  load_sshd_fixture
  version="OpenSSH_8.9p1 Ubuntu-3"
  expect_sshd_refusal "OpenSSH 9.0" check_sshd_readiness
}

case_sshd_preflight_checks_package_for_legacy_daemon() {
  load_sshd_fixture
  local owner=openssh-server fixture_package="installed 1:9.0p1-1ubuntu1"
  dpkg-query() {
    case "$1" in
      -S) echo "$owner: $2" ;;
      -W) echo "$fixture_package" ;;
    esac
  }
  version="OpenSSH_10.invalid"
  expect_sshd_refusal "Cannot parse" check_sshd_readiness
  version_status=1 version="unknown failure"
  expect_sshd_refusal "Cannot determine" check_sshd_readiness
  version="unknown option -- Version"
  expect_sshd_refusal "Cannot determine" check_sshd_readiness
  version=$'unknown option -- V\r\nOpenSSH_9.0p1\nusage: sshd'
  check_sshd_readiness
  owner=other expect_sshd_refusal "Cannot determine" check_sshd_readiness
  fixture_package="installed 8.9p1-1" expect_sshd_refusal "OpenSSH 9.0" check_sshd_readiness
  fixture_package="config-files 1:9.1p1-2" expect_sshd_refusal "Cannot parse" check_sshd_readiness
}

case_sshd_preflight_rejects_classical_only() {
  load_sshd_fixture
  version=OpenSSH_10.0p1
  offer="kexalgorithms curve25519-sha256"
  expect_sshd_refusal KexAlgorithms check_sshd_readiness
}

case_sshd_preflight_checks_service_options() {
  load_sshd_fixture
  printf '%s\n' '# SSHD_OPTS="-f /example"' 'SSHD_OPTS="-4"' > "$SSHD_DEFAULTS"
  check_sshd_readiness
  printf '%s\n' 'SSHD_OPTS="-oKexAlgorithms=curve25519-sha256"' > "$SSHD_DEFAULTS"
  expect_sshd_refusal SSHD_OPTS check_sshd_readiness
  printf '%s\n' 'SSHD_OPTS="-4f /etc/ssh/other"' > "$SSHD_DEFAULTS"
  expect_sshd_refusal SSHD_OPTS check_sshd_readiness
  printf '%s\n' 'SSHD_OPTS="-oInclude=/etc/ssh/other"' > "$SSHD_DEFAULTS"
  expect_sshd_refusal SSHD_OPTS check_sshd_readiness
  printf '%s\n' 'SSHD_OPTS="-4' '-oKexAlgorithms=curve25519-sha256"' > "$SSHD_DEFAULTS"
  expect_sshd_refusal SSHD_OPTS check_sshd_readiness
}

case_sshd_preflight_requires_successful_probe_and_exact_kex() {
  load_sshd_fixture
  probe_status=1 expect_sshd_refusal "sshd -T failed" check_sshd_readiness
  offer="other mlkem768x25519-sha256"
  expect_sshd_refusal KexAlgorithms check_sshd_readiness
  offer="kexalgorithms xsntrup761x25519-sha512,mlkem768x25519-sha256-extra"
  expect_sshd_refusal KexAlgorithms check_sshd_readiness
}

case_sshd_preflight_accepts_mixed_hybrid_offers() {
  load_sshd_fixture
  local hybrid
  for hybrid in sntrup761x25519-sha512 sntrup761x25519-sha512@openssh.com; do
    offer="kexalgorithms curve25519-sha256,$hybrid" check_sshd_readiness
  done
  version="OpenSSH_10.0p1"
  for hybrid in mlkem768x25519-sha256 mlkem768nistp256-sha256; do
    offer="kexalgorithms $hybrid,curve25519-sha256" check_sshd_readiness
  done
}

case_sshd_preflight_real_daemon() {
  need_sshd
  load_sshd_checks
  write_sshd_config 'KexAlgorithms sntrup761x25519-sha512@openssh.com,curve25519-sha256'
  check_sshd_readiness
  write_sshd_config 'KexAlgorithms curve25519-sha256'
  expect_sshd_refusal KexAlgorithms check_sshd_readiness
}

case_sshd_match_overrides_flags_weakened_auth() {
  load_sshd_checks
  write_sshd_config 'Match Address 10.0.0.0/8' '  PasswordAuthentication yes' \
    'Match User deploy' '  PermitRootLogin=yes' '  KbdInteractiveAuthentication no'
  local out
  out="$(match_auth_overrides "$SSHD_CONFIG")"
  [[ "$(wc -l <<< "$out")" -eq 2 ]] || fail "expected 2 overrides, got: $out"
  [[ "$out" == *":6: PasswordAuthentication yes"* && "$out" == *":8: PermitRootLogin=yes"* ]] \
    || fail "wrong overrides: $out"
}

case_sshd_match_overrides_ignores_global_and_no() {
  load_sshd_checks
  write_sshd_config 'Match Address 10.0.0.0/8' '  PasswordAuthentication no' '  X11Forwarding yes'
  [[ -z "$(match_auth_overrides "$SSHD_CONFIG")" ]] || fail "flagged a safe Match block"
}

case_sshd_effective_rejects_lost_hybrid_offer() {
  load_sshd_fixture
  check_sshd_readiness
  offer=$'passwordauthentication no\nkbdinteractiveauthentication no\npermitrootlogin without-password\nkexalgorithms curve25519-sha256'
  expect_sshd_refusal KexAlgorithms verify_sshd_effective
}

case_sshd_effective_passes_hardened_config() {
  need_sshd
  load_sshd_checks
  write_sshd_config
  verify_sshd_effective 2> "$TEST_ROOT/err" || fail "rejected a hardened config: $(< "$TEST_ROOT/err")"
}

case_sshd_effective_rejects_match_on_trusted_subnet() {
  need_sshd
  load_sshd_checks
  write_sshd_config 'Match Address 192.168.1.0/24' '  PasswordAuthentication yes'
  if (verify_sshd_effective 2> "$TEST_ROOT/err"); then
    fail "accepted passwords from a trusted subnet"
  fi
  grep -q 'allows passwords' "$TEST_ROOT/err" || fail "wrong error: $(< "$TEST_ROOT/err")"
}

# --- git/defaults.sh: SSH signing --------------------------------------------

# Run git/defaults.sh from DIR, like ./install does from ~/.dotfiles.
run_git_defaults() { (cd "$1" && bash "$DOTFILES/git/defaults.sh" > /dev/null); }

# Commit in a new repository outside the personal paths; print git's status.
commit_elsewhere() {
  local repo="$TEST_ROOT/elsewhere.$RANDOM"
  git init -q "$repo"
  git -C "$repo" -c user.name=t -c user.email=t@example.com \
    commit -q --allow-empty -m test > /dev/null 2>&1
}

case_git_signing_ignores_key_from_includeif() {
  local key
  ssh-keygen -q -t ed25519 -N '' -f "$TEST_ROOT/sign" > /dev/null
  git init -q "$HOME/.dotfiles"
  git config -f "$HOME/.gitconfig-personal" user.signingkey "$TEST_ROOT/sign.pub"
  run_git_defaults "$HOME/.dotfiles" || fail "defaults.sh failed"
  key="$(git config --global --get commit.gpgsign || true)"
  [[ "$key" != true ]] || fail "commit.gpgsign=true globally for a personal-only key"
  commit_elsewhere || fail "commit in an unrelated repository failed"
}

case_git_signing_on_for_global_key() {
  ssh-keygen -q -t ed25519 -N '' -f "$TEST_ROOT/sign" > /dev/null
  git config --global include.path "$HOME/.gitconfig.local"
  git config -f "$HOME/.gitconfig.local" user.signingkey "$TEST_ROOT/sign.pub"
  run_git_defaults "$HOME" || fail "defaults.sh failed"
  [[ "$(git config --global --get commit.gpgsign)" == true ]] || fail "commit.gpgsign not set"
  [[ "$(git config --global --get tag.gpgsign)" == true ]] || fail "tag.gpgsign not set"
}

case_git_signing_off_after_key_removed() {
  ssh-keygen -q -t ed25519 -N '' -f "$TEST_ROOT/sign" > /dev/null
  git config --global include.path "$HOME/.gitconfig.local"
  git config -f "$HOME/.gitconfig.local" user.signingkey "$TEST_ROOT/sign.pub"
  run_git_defaults "$HOME" || fail "defaults.sh failed (first run)"
  git config -f "$HOME/.gitconfig.local" --unset user.signingkey
  run_git_defaults "$HOME" || fail "defaults.sh failed (second run)"
  [[ -z "$(git config --global --get commit.gpgsign || true)" ]] || fail "commit.gpgsign still set"
  [[ -z "$(git config --global --get tag.gpgsign || true)" ]] || fail "tag.gpgsign still set"
  commit_elsewhere || fail "commit failed after the key was removed"
}

case_home_error_handling() {
  python3 -IB "$DOTFILES/test/home-errors.py"
}

# --- lib/ui/ & lib/io_handlers.sh -------------------------------------------

case_ui_bash_plain_no_shlvl_and_yellow_warn() {
  local out
  out=$(DOTFILES_UI=plain NO_COLOR=1 bash -c '
    source "$DOTFILES/lib/io_handlers.sh"
    log_info "hello"
    log_success "good"
    log_warn "careful"
    log_error "bad"
  ')
  [[ "$out" == *"[ .. ] hello"* ]] || fail "missing plain info: $out"
  [[ "$out" == *"[ OK ] good"* ]] || fail "missing plain success: $out"
  [[ "$out" == *"[ !! ] careful"* ]] || fail "missing plain warn: $out"
  [[ "$out" == *"[FAIL] bad"* ]] || fail "missing plain error: $out"
  # No SHLVL leading indentation on plain lines.
  grep -Fxq '[ .. ] hello' <<< "$out" || fail "unexpected indentation: $out"
  # Verify log_warn uses yellow (not blue) when color is enabled.
  local colored
  colored=$(NO_COLOR='' DOTFILES_UI=plain COLORTERM='' TERM=xterm bash -c '
    source "$DOTFILES/lib/io_handlers.sh"
    UI_COLOR=1
    UI_TRUECOLOR=0
    log_warn "warn-color"
  ')
  [[ "$colored" == *$'\033[93m'* ]] || fail "log_warn did not use yellow ANSI: $(printf '%q' "$colored")"
}

case_ui_bash_pills_and_no_color_override() {
  local pills_out plain_out
  pills_out=$(NO_COLOR='' TERM=xterm-256color DOTFILES_UI=pills COLORTERM=truecolor LANG=en_US.UTF-8 COLUMNS=80 bash -c '
    source "$DOTFILES/lib/io_handlers.sh"
    ui_banner dotfiles mauve "title:home install" "role:mac-work" "id:work" "os:macOS" "+private"
    ui_phase "Home plan" mauve "writes confined to \$HOME"
    ui_footer Done "All set"
  ')
  [[ "$pills_out" == *"λ dotfiles"* ]] || fail "missing λ banner: $pills_out"
  [[ "$pills_out" == *"home install"* ]] || fail "missing bold title in banner: $pills_out"
  [[ "$pills_out" == *"role: mac-work"* ]] || fail "missing role pill: $pills_out"
  [[ "$pills_out" == *"macOS"* ]] || fail "missing OS pill: $pills_out"
  [[ "$pills_out" == *"+private"* ]] || fail "missing +private pill: $pills_out"
  [[ "$pills_out" == *"────────────────────"* ]] || fail "missing horizontal divider rule: $pills_out"
  [[ "$pills_out" == *"◆"* ]] || fail "missing phase diamond: $pills_out"
  [[ "$pills_out" == *"writes confined to \$HOME"* ]] || fail "missing phase detail: $pills_out"

  plain_out=$(NO_COLOR=1 DOTFILES_UI=pills bash -c '
    source "$DOTFILES/lib/io_handlers.sh"
    log_info "clean"
  ')
  [[ "$plain_out" == "[ .. ] clean" ]] || fail "NO_COLOR did not override pills: $(printf '%q' "$plain_out")"
}

case_ui_bash_nav_prompts() {
  local ans rc=0
  ans=$(DOTFILES_YES=0 DOTFILES_NONINTERACTIVE=0 bash -c '
    source "$DOTFILES/lib/io_handlers.sh"
    dotfiles_noninteractive() { return 1; }
    prompt_choice_nav 1 "Pick one" Alpha Beta
  ' <<< "b" 2>/dev/null) || rc=$?
  (( rc == 2 )) || fail "expected rc=2 for back, got $rc (ans=$ans)"

  rc=0
  DOTFILES_YES=0 DOTFILES_NONINTERACTIVE=0 bash -c '
    source "$DOTFILES/lib/io_handlers.sh"
    dotfiles_noninteractive() { return 1; }
    prompt_confirmation_nav 1 "Proceed?" y
  ' <<< "back" 2>/dev/null || rc=$?
  (( rc == 2 )) || fail "expected rc=2 for confirmation back, got $rc"
}

# --- lib/machine_role.sh: first-class profiles ------------------------------

case_profiles_first_class_and_compat() {
  source "$DOTFILES/lib/machine_role.sh"

  load_machine_role personal-arch personal install
  [[ "$role_shell" == "zsh/zshrc.symlink" && "$role_tmux" == "auto-attach" ]] || fail "personal-arch shell/tmux wrong"
  [[ " ${role_configs[*]} " == *" opencode "* ]] || fail "personal-arch personal missing opencode"

  load_machine_role mac-work personal install
  [[ "$role_shell" == "zsh/profiles/mac-work.zsh" && "$role_tmux" == "manual" ]] || fail "mac-work shell/tmux wrong ($role_shell / $role_tmux)"
  [[ " ${role_configs[*]} " != *" opencode "* ]] || fail "mac-work must exclude opencode"
  [[ " ${role_configs[*]} " != *" tmux "* ]] || fail "mac-work must exclude tmux config"
  [[ " ${role_configs[*]} " == *" ghostty "* ]] || fail "mac-work must keep ghostty config"
  [[ " ${role_configs[*]} " == *" rex "* ]] || fail "mac-work must include rex config"
  [[ " ${role_recipes[*]} " != *" tmux-plugins "* ]] || fail "mac-work must exclude tmux-plugins recipe"
  [[ " ${role_packages[*]} " != *" tmux "* ]] || fail "mac-work must exclude tmux package"
  [[ " ${role_brew_exclude[*]} " == *" tmux "* ]] || fail "mac-work must exclude tmux from Brewfile"
  [[ "$(machine_role_identity_hint mac-work)" == "work" ]] || fail "mac-work identity hint should be work"

  # Fresh installs hide `default`; legacy saved `default` keeps it first.
  local fresh_choices saved_default_choices
  fresh_choices=$(machine_role_choices "")
  if grep -Fxq 'default' <<< "$fresh_choices"; then
    fail "fresh machine_role_choices must hide default: $fresh_choices"
  fi
  saved_default_choices=$(machine_role_choices "default")
  [[ "$(head -1 <<< "$saved_default_choices")" == "default" ]] || fail "saved default must appear first: $saved_default_choices"

  load_machine_role headless-ssh work install
  [[ "$role_shell" == "zsh/profiles/headless-ssh.zsh" && "$role_tmux" == "manual" ]] || fail "headless-ssh shell/tmux wrong"
  [[ "${role_configs[*]}" == "atuin nvim themes tmux" ]] || fail "headless-ssh configs wrong: ${role_configs[*]}"
  [[ " ${role_configs[*]} " != *" ghostty "* ]] || fail "headless-ssh must not include desktop configs"
  [[ " ${role_recipes[*]} " == *" sesh "* ]] || fail "headless-ssh must include sesh recipe for tmux prefix+T"
  local expected_terminal_packages="${role_packages[*]}"

  load_machine_role cyber-study-lab unknown install
  [[ "$role_shell" == "zsh/profiles/kali-study.zsh" && "$role_tmux" == "manual" ]] || fail "cyber-study-lab wrong"
  [[ "${role_packages[*]}" == "$expected_terminal_packages" ]] || fail "study role differs from headless CLI defaults"
  [[ "${role_configs[*]}" == 'atuin nvim themes tmux' ]] || fail "study role missing terminal configs"

  # kali-study enforces Kali Linux and matches cyber-study-lab on Kali.
  linux_distribution_is() { return 1; }
  if load_machine_role kali-study work install 2>/dev/null; then
    fail "kali-study should fail on non-Kali"
  fi
  linux_distribution_is() { [[ "$1" == "kali" ]]; }
  load_machine_role kali-study work install || fail "kali-study failed when linux_distribution_is=kali"
  [[ "$role_shell" == "zsh/profiles/kali-study.zsh" && "$role_tmux" == "manual" ]] || fail "kali-study wrong on Kali"
  [[ "${role_packages[*]}" == "$expected_terminal_packages" && " ${role_packages[*]} " == *' neovim '* ]] ||
    fail "Kali terminal defaults missing"

  load_machine_role default personal install
  [[ "$role_shell" == "zsh/zshrc.symlink" && "$role_tmux" == "auto-attach" ]] || fail "default profile broken"
}

case_fd_find_command() {
  source "$DOTFILES/lib/package_installer.sh"
  local bin="$TEST_ROOT/bin" dest="$HOME/.local/bin/fd"
  mkdir -p "$bin"
  ln -s "$(type -P mkdir)" "$bin/mkdir"
  ln -s "$(type -P ln)" "$bin/ln"
  printf '#!/bin/sh\necho fd-fixture\n' > "$bin/fdfind"
  chmod +x "$bin/fdfind"
  PKG_MANAGER=apt
  PKG_INSTALL=true
  is_package_available() { return 0; }
  _ensure_apt_updated() { return 0; }
  PATH="$bin" install_package fd || fail 'fd install failed'
  [[ -L $dest && $("$dest") == fd-fixture ]] || fail 'fd is not available to subprocesses'
  PATH="$bin" ensure_fd_command || fail 'fd repair should be idempotent'
  rm "$dest"
  ln -s "$HOME/custom-fd" "$dest"
  PATH="$bin" ensure_fd_command || fail 'fd check failed with existing link'
  [[ $(readlink "$dest") == "$HOME/custom-fd" ]] || fail 'overwrote a dangling user link'
  rm "$dest"
  echo mine > "$dest"
  PATH="$bin" ensure_fd_command || fail 'fd check failed with existing file'
  [[ ! -L $dest && $(< "$dest") == mine ]] || fail 'overwrote a user file'
}

case_package_catalog() {
  source "$DOTFILES/lib/machine_role.sh"
  OSTYPE=darwin
  load_machine_role mac-work work install
  load_package_catalog install
  [[ "${extra_packages[*]}" == 'tmux' ]] || fail "mac-work should offer tmux as an extra"
  [[ " ${unavailable_packages[*]} " == *' wl-clipboard '* && " ${unavailable_packages[*]} " == *' wayle '* ]] ||
    fail "Linux-only actions should be disabled on macOS"
  (( ${#unavailable_packages[@]} == ${#unavailable_reasons[@]} )) || fail "every disabled action needs a reason"
  [[ " ${available_recipes[*]} " == *' tmux-plugins '* ]] || fail "mac-work should offer tmux-plugins as an extra"
  load_package_catalog update
  [[ "${available_recipes[*]}" == 'brewfile' ]] || fail "only brewfile can run as an update recipe"

  OSTYPE=linux-gnu
  linux_distribution_is() { [[ $1 == kali ]]; }
  has_hyprland() { return 1; }
  load_machine_role kali-study personal install
  load_package_catalog install
  [[ " ${extra_packages[*]} " == *' tealdeer '* && " ${extra_packages[*]} " != *' neovim '* ]] ||
    fail "Kali extras should add compatible packages without duplicating defaults"
  [[ " ${available_recipes[*]} " == *' git_tools '* && " ${unavailable_packages[*]} " == *' brewfile '* ]] ||
    fail "Kali install recipe availability is incorrect"
  load_package_catalog update
  [[ ${#available_recipes[@]} == 0 ]] || fail "Linux update must not run install recipes"

  # A derivative with ID_LIKE=arch also supports the AUR recipe.
  linux_distribution_is() { [[ $1 == arch && ${2:-} == family ]]; }
  pacman() { :; }
  load_machine_role headless-ssh personal install
  load_package_catalog install
  [[ " ${available_recipes[*]} " == *' yay '* ]] || fail "Arch derivatives with pacman should offer yay"
}

case_ui_and_wizard_suite() {
  python3 -IB "$DOTFILES/test/ui-wizard.py"
}

# --- run ---------------------------------------------------------------------

pattern="${1:-}"
while read -r name; do
  [[ -z "$pattern" || "$name" == *"$pattern"* ]] && run_case "$name"
done < <(declare -F | awk '{print $3}' | grep '^case_')

echo "$passed passed, $failed failed"
((failed == 0))
