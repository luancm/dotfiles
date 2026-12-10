#!/usr/bin/env bash
# The work/personal profile in machine.conf is independent of the install role.
source "$DOTFILES/lib/machine_profile.sh"

linux_distribution_is() {
    [[ $OSTYPE == linux* && -r /etc/os-release ]] &&
        grep -Eq "^ID=($1|\"$1\"|'$1')$" /etc/os-release
}

has_hyprland() {
    [[ $OSTYPE == linux* ]] &&
        { [[ ${XDG_CURRENT_DESKTOP:-} == *Hyprland* ]] || command -v Hyprland >/dev/null; }
}

load_machine_role() {
    local role=$1 identity=$2 operation=${3:-install} key package os
    role_configs=()
    role_packages=()
    role_recipes=()
    role_home_actions=()
    role_required=(zsh starship)
    case "$role" in
        default)
            role_shell=zsh/zshrc.symlink
            role_tmux=auto-attach
            role_configs=(atuin ghostty mise nvim themes tmux)
            if [[ $identity == personal ]]; then role_configs+=(opencode); fi
            if has_hyprland; then role_configs+=(hypr satty waybar wayle wlogout); fi
            role_home_actions=(git agents)
            while read -r key _ package os _; do
                [[ -n $key && $key != \#* ]] || continue
                [[ $os != linux || $OSTYPE == linux* ]] || continue
                [[ $os != mac || $OSTYPE == darwin* ]] || continue
                role_packages+=("$package")
            done < "$DOTFILES/lib/tools.list"
            role_packages+=(starship)
            role_recipes=(build_tools git_tools go nvm sesh atuin-import tmux-plugins zsh-login)
            if [[ $OSTYPE == darwin* ]]; then role_recipes+=(brewfile docker)
            elif command -v pacman >/dev/null; then role_recipes+=(docker); fi
            if command -v pacman >/dev/null; then role_recipes+=(yay); fi
            if has_hyprland; then
                role_recipes+=(pipewire satty)
                if linux_distribution_is arch && command -v Hyprland >/dev/null && command -v yay >/dev/null; then
                    role_recipes+=(session_management wayle)
                fi
            fi
            ;;
        kali-study)
            linux_distribution_is kali || { echo 'The kali-study role requires Kali Linux.' >&2; return 1; }
            role_shell=zsh/profiles/kali-study.zsh
            role_tmux=manual
            role_packages=(zsh starship)
            ;;
        *) printf 'Unknown machine role: %s\n' "$role" >&2; return 1 ;;
    esac
    role_home_actions+=(localrc)
    if [[ $operation == update ]]; then
        role_recipes=()
        if [[ $OSTYPE == darwin* ]]; then role_recipes+=(brewfile); fi
    fi
}

has_role_tool() {
    local path
    if path=$(type -P "$1") && [[ -f $path && -x $path ]]; then return 0; fi
    [[ $1 == starship && -f $HOME/.local/bin/starship && -x $HOME/.local/bin/starship ]]
}

preview_machine_role() {
    local role=$1 identity=$2 tool
    printf 'Machine role: %s\nIntegration identity: %s\n' "$role" "$identity"
    printf 'Shell config: %s\ntmux startup: %s\n' "$role_shell" "$role_tmux"
    printf 'Config directories: %s\n' "${role_configs[*]:-none}"
    if [[ ${3:-system} == home ]]; then printf 'Available separately with ./setup-system:\n'; fi
    printf 'System packages: %s\nSystem actions: %s\n' "${role_packages[*]}" "${role_recipes[*]:-none}" | fold -s -w 76
    for tool in "${role_required[@]}"; do
        has_role_tool "$tool" || printf 'Shell setup needs %s. Install it with ./setup-system.\n' "$tool"
    done
}
