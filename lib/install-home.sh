#!/usr/bin/env bash
# Resolve the role and saved home actions for the trusted publisher.
set -euo pipefail

# The updater reading this script's stdout can predate the fetched revision.
# Callers that did not request a format expect the original v1 record too.
if [[ ${DOTFILES_HOME_PLAN_VERSION:-1} != 1 ]]; then
    echo 'Incompatible home plan: this installer supports v1' >&2
    exit 1
fi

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
private_override=
ssh_override=
role=$(machine_fact role) || role=default
identity=$(machine_profile) || identity=unknown
while (( $# )); do
    if [[ ${DOTFILES_COMMAND:-install} == update ]]; then
        case "$1" in
            --yes|-y|--preview|--forget-answers) ;;
            *) printf 'Unknown update option: %s. Use ./install to change setup choices.\n' "$1" >&2; exit 1 ;;
        esac
    fi
    case "$1" in
        --preview) preview=1 ;;
        --private-hook) private_override=yes ;;
        --no-private-hook) private_override=no ;;
        --ssh-key) ssh_override=yes ;;
        --no-ssh-key) ssh_override=no ;;
        --role)
            (( $# >= 2 )) || { echo '--role requires a value' >&2; exit 1; }
            role=$2
            shift ;;
        --identity)
            (( $# >= 2 )) || { echo '--identity requires work or personal' >&2; exit 1; }
            case $2 in work|personal) identity=$2 ;; *) echo '--identity requires work or personal' >&2; exit 1 ;; esac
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
load_machine_role "$role" "$identity"
if (( !preview )) && ! dotfiles_noninteractive && [[ ${DOTFILES_COMMAND:-install} == install ]]; then
    printf 'Enter keeps the capitalized choice. You can cancel after the preview.\n' >&2
    if linux_distribution_is kali; then
        if [[ $role == kali-study ]]; then other=default; else other=kali-study; fi
        role=$(prompt_choice 'Which machine setup?' "$role" "$other")
    fi
    case $identity in
        work) identity=$(prompt_choice 'Which identity should integrations use?' Work Personal) ;;
        personal) identity=$(prompt_choice 'Which identity should integrations use?' Personal Work) ;;
        *) identity=$(prompt_choice 'Which identity should integrations use?' Unknown Work Personal) ;;
    esac
fi
load_machine_role "$role" "$identity"
available=("${role_home_actions[@]}" private_hook ssh_key)
declare -A label=(
    [git]='Apply dotfiles aliases and defaults to your global Git config'
    [agents]='Link agent instructions and skills from ~/.agents'
    [localrc]='Keep ~/.localrc and backups private (create it if missing)'
    [private_hook]='Run install/update scripts from your private dotfiles checkout'
    [ssh_key]='Create an SSH key pair at ~/.ssh/id_ed25519 if missing'
)
selected=()
summary=()
choices=()
edit=0
if (( !preview )) && ! dotfiles_noninteractive && [[ ${DOTFILES_COMMAND:-install} == install ]]; then
    prompt_confirmation 'Choose optional settings one by one?' n && edit=1
fi
for action in "${available[@]}"; do
    case $action in private_hook|ssh_key) value=no ;; *) value=yes ;; esac
    if (( !FORGET_ANSWERS )); then
        stored=$(machine_fact "home_$action") || stored=
        case $stored in yes|no) value=$stored ;; esac
    fi
    case $action in
        private_hook) value=${private_override:-$value} ;;
        ssh_key) value=${ssh_override:-$value} ;;
    esac
    if (( edit )); then
        if prompt_confirmation "${label[$action]}?" "${value:0:1}"; then value=yes; else value=no; fi
    fi
    summary+=("  $value  ${label[$action]}")
    choices+=("home_$action=$value")
    if [[ $value == yes ]]; then selected+=("$action"); fi
done
preview_machine_role "$role" "$identity" home
printf 'Home settings for install and update:\n'
printf '%s\n' "${summary[@]}"
if (( FORGET_ANSWERS )); then printf 'Clear saved installer answers on apply: %s\n' "$(install_answers_path)" >&2; fi
activate=1
for tool in "${role_required[@]}"; do has_role_tool "$tool" || activate=0; done
# v1: preview text and nine fields, each terminated by NUL. Keep the order
# fixed for v1 readers. Flags are 0/1; the last three fields are space-separated
# action names, config groups, and home_ACTION=yes/no settings. Empty lists
# are empty fields. Any new layout requires explicit version negotiation.
printf '\0'
printf '%s\0' "$role" "$identity" "$role_shell" "$activate" "$preview" "$FORGET_ANSWERS" "${selected[*]}" "${role_configs[*]}" "${choices[*]}"
