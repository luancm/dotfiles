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
    local role=$1 identity=$2 key package os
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
            role_home_actions=(git agents localrc)
            while read -r key _ package os _; do
                [[ -n $key && $key != \#* ]] || continue
                [[ $os != linux || $OSTYPE == linux* ]] || continue
                [[ $os != mac || $OSTYPE == darwin* ]] || continue
                role_packages+=("$package")
            done < "$DOTFILES/lib/tools.list"
            role_recipes=(build_tools git_tools go nvm sesh starship tmux-plugins zsh-login)
            if [[ $OSTYPE == darwin* ]]; then role_recipes+=(brewfile); else role_recipes+=(docker); fi
            if command -v pacman >/dev/null; then role_recipes+=(yay); fi
            if has_hyprland; then role_recipes+=(pipewire satty session_management wayle); fi
            ;;
        kali-study)
            linux_distribution_is kali || { echo 'The kali-study role requires Kali Linux.' >&2; return 1; }
            role_shell=zsh/profiles/kali-study.zsh
            role_tmux=manual
            role_packages=(zsh starship)
            ;;
        *) printf 'Unknown machine role: %s\n' "$role" >&2; return 1 ;;
    esac
}

has_role_tool() {
    local path
    path=$(type -P "$1") && [[ -f $path && -x $path ]]
}

preview_machine_role() {
    local role=$1 identity=$2 tool
    load_machine_role "$role" "$identity" || return 1
    printf 'Machine role: %s\nIntegration identity: %s\n' "$role" "$identity"
    printf 'Shell config: %s\ntmux startup: %s\n' "$role_shell" "$role_tmux"
    printf 'Config directories: %s\n' "${role_configs[*]:-none}"
    printf 'Home actions: %s\n' "${role_home_actions[*]:-none}"
    printf 'System packages: %s\nSystem actions: %s\n' "${role_packages[*]}" "${role_recipes[*]:-none}"
    for tool in "${role_required[@]}"; do
        has_role_tool "$tool" || printf 'Missing %s (use ./setup-system)\n' "$tool"
    done
}
