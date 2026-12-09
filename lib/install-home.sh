#!/usr/bin/env bash
#
# install all things
#
# Flags:
#   --forget-answers  Clear cached install prompt answers and re-ask opt-in bundles.
#   --yes             Accept prompt defaults (non-interactive / CI).
set -euo pipefail

if ((BASH_VERSINFO[0] < 4)); then
	echo "Bash 4+ is required (found $BASH_VERSION). On macOS: brew install bash" >&2
	exit 1
fi

DOTFILES="$(cd "$(dirname "${BASH_SOURCE[0]}")/.."; pwd -P)"
export DOTFILES
source "$DOTFILES/lib/io_handlers.sh"

source "$DOTFILES/lib/machine_role.sh"
FORGET_ANSWERS=0
preview=0
override=0
role=$(machine_fact role) || role=default
identity=$(machine_profile) || identity=unknown
while (( $# )); do
    case "$1" in
        --preview) preview=1 ;;
        --role)
            (( $# >= 2 )) || { echo '--role requires a value' >&2; exit 1; }
            override=1
            role=$2
            shift ;;
        --identity)
            (( $# >= 2 )) || { echo '--identity requires work or personal' >&2; exit 1; }
            override=1
            case $2 in work|personal) identity=$2 ;; *) exit 1 ;; esac
            shift ;;
        --forget-answers) FORGET_ANSWERS=1 ;;
        --yes|-y) export DOTFILES_YES=1 DOTFILES_NONINTERACTIVE=1 ;;
        -h|--help)
            echo 'Usage: ./install [--preview] [--role ROLE] [--identity work|personal] [--forget-answers] [--yes]'
            exit 0 ;;
        *) printf 'Unknown argument: %s\n' "$1" >&2; exit 1 ;;
    esac
    shift
done
if (( preview )); then
    preview_machine_role "$role" "$identity"
    exit
fi
if ! dotfiles_noninteractive; then
    saved_role=$role
    saved_identity=$identity
    if linux_distribution_is kali; then
        if [[ $role == kali-study ]]; then
            role=$(prompt_choice 'Machine role' kali-study default)
        else
            role=$(prompt_choice 'Machine role' default kali-study)
        fi
    fi
    case $identity in
        work) identity=$(prompt_choice 'Integration identity' Work Personal) ;;
        personal) identity=$(prompt_choice 'Integration identity' Personal Work) ;;
        *) identity=$(prompt_choice 'Integration identity' Unknown Work Personal) ;;
    esac
    preview_machine_role "$role" "$identity"
    if (( FORGET_ANSWERS )); then printf 'Reset on apply: %s\n' "$(install_answers_path)"; fi
    prompt_confirmation 'Apply this home setup?' n || exit 0
    [[ $role == "$saved_role" && $identity == "$saved_identity" ]] || override=1
fi
# Until the staged publisher supports a role's complete home file set, never
# let a role selection fall through to the legacy workstation installer.
if (( override )) || [[ $role != default ]]; then
    echo 'Profile application requires staged home setup. Use --preview to inspect the selection.' >&2
    exit 1
fi

if [[ "$FORGET_ANSWERS" -eq 1 ]]; then
	clear_install_answers
fi

setup_ssh() {
	if [ -f ~/.ssh/id_ed25519.pub ]; then
		log_success 'SSH: Already configured in ~/.ssh/id_ed25519.pub'
		return 0
	fi

	# ssh-keygen asks for a passphrase on the terminal.
	if dotfiles_noninteractive; then
		log_info 'SSH: No terminal; skipping key generation. Run `ssh-keygen -t ed25519` later.'
		return 0
	fi

	if ! remembered_confirmation ssh_keygen 'SSH: Do you want to configure ssh?'; then
		log_success 'SSH: Skipping ssh configuration'
		return 0
	fi

	ssh-keygen -t ed25519
	log_success 'SSH: Configured successfully'
}

# ================================================ #
# ============== Start Installation ============== #
# ================================================ #

log_info "❯❯ Installing dependencies..."
bash "$DOTFILES/lib/install_dependencies.sh"

# Call installers
mapfile -t installers < <(find -H "$DOTFILES" -maxdepth 3 -name 'install.sh' -not -path '*.git*')
for installer in "${installers[@]}"; do
	log_info "❯❯ Installing $installer"
	bash "$installer"
done

log_info "❯❯ Creating Symlinks"
# Bootstrap the machine declaration (asks once, never overwrites); the AI
# config gates below read it.
source "$DOTFILES/lib/machine_profile.sh"
ensure_machine_profile
bash "$DOTFILES/lib/create_symlinks.sh"
bash "$DOTFILES/lib/secure_localrc.sh"

setup_ssh

bash "$DOTFILES/lib/run_private_hook.sh" install

log_info '❯❯ Linking shared agent configuration'
bash "$DOTFILES/lib/create_agent_symlinks.sh"

log_success 'All installed!'
