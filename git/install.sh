#!/usr/bin/env bash
set -euo pipefail

if [[ -z "${DOTFILES:-}" ]]; then echo 'Dotfiles were not installed, to install run `bash ~/.dotfiles/install`'; exit 1; fi
source "$DOTFILES/lib/io_handlers.sh"
source "$DOTFILES/git/global-setting.sh"
git_output=${DOTFILES_GIT_STAGE:-$HOME}

setup_git() {
	# `git config --get` returns 1 when the key is missing; tolerate that under set -e.
	if [[ "$(git config --global --get dotfiles.managed || true)" = "true" ]]; then
		log_success "Git: Already managed by dotfiles"
		return 0
	fi

	log_info 'Git: Setting up gitconfig'
	if [[ -f $git_output/.gitconfig ]]; then
		local backup
		backup="$git_output/.gitconfig.backup.$(date +%Y%m%d%H%M%S)"
		log_info 'Git: You already have a .gitconfig. Making a backup...'
		cp -p "$git_output/.gitconfig" "$backup"
		log_success "Git: Backed up ~/.gitconfig to $backup"
	fi

	local name email
	if ! has_global_git_setting user.name; then
		name="$(get_input 'Git: What is your author name?')"
		if [[ -n $name ]]; then git config --global user.name "$name"; fi
	fi
	if ! has_global_git_setting user.email; then
		email="$(get_input 'Git: What is your author email?')"
		if [[ -n $email ]]; then git config --global user.email "$email"; fi
	fi
	# Git expands this tilde when it reads the file in the user's final home.
	# shellcheck disable=SC2088
	if ! git config --global --get-all include.path | grep -Fxq '~/.gitconfig.local'; then
		git config --global --add include.path '~/.gitconfig.local'
	fi
	git config --global dotfiles.managed true
}

# Machine-local git settings (untracked), loaded through include.path.
ensure_gitconfig_local() {
	local f="$git_output/.gitconfig.local"
	[[ -e "$f" ]] && return 0
	cat > "$f" <<'EOF'
# Machine-local git settings (untracked). Loaded from ~/.gitconfig.
#
# SSH commit signing: set the key here, then run ./update. git/defaults.sh
# turns on commit.gpgsign and tag.gpgsign when user.signingkey is set.
# [user]
# 	signingkey = ~/.ssh/id_ed25519.pub
#
# A key for one identity only (e.g. ~/.gitconfig-personal) also needs
# [commit] gpgsign = true in that file.
EOF
	log_success 'Git: Created ~/.gitconfig.local'
}

setup_git
ensure_gitconfig_local

log_info 'Git: Creating aliases'
source "$DOTFILES/git/aliases.sh"

log_info 'Git: Applying defaults'
source "$DOTFILES/git/defaults.sh"

log_success 'Git: Successfully configured'
