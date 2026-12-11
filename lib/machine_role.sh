#!/usr/bin/env bash
# The work/personal profile in machine.conf is independent of the install role.
# shellcheck source=lib/machine_profile.sh
source "$DOTFILES/lib/machine_profile.sh"

linux_distribution_is() {
    [[ $OSTYPE == linux* && -r /etc/os-release ]] &&
        grep -Eq "^ID=($1|\"$1\"|'$1')$" /etc/os-release
}

has_hyprland() {
    [[ $OSTYPE == linux* ]] &&
        { [[ ${XDG_CURRENT_DESKTOP:-} == *Hyprland* ]] || command -v Hyprland >/dev/null; }
}

_load_tools_list_packages() {
    local key _ package os
    while read -r key _ package os _; do
        [[ -n $key && $key != \#* ]] || continue
        [[ $os != linux || $OSTYPE == linux* ]] || continue
        [[ $os != mac || $OSTYPE == darwin* ]] || continue
        role_packages+=("$package")
    done < "$DOTFILES/lib/tools.list"
    role_packages+=(starship)
}

# Identity hint suggested when choosing a role interactively and identity is unset.
machine_role_identity_hint() {
    case "$1" in
        mac-work) echo work ;;
        personal-arch) echo personal ;;
        *) echo '' ;;
    esac
}

# Structured metadata for the interactive profile picker (plain fallback):
#   title|home_scope|system_scope
machine_role_summary() {
    case "$1" in
        personal-arch)
            printf '%s|%s|%s\n' \
                'Personal Arch / Hyprland workstation' \
                'zsh + auto-tmux, full CLI/desktop configs, git & agents' \
                'Full CLI + desktop packages, docker/yay & Hyprland recipes' ;;
        mac-work)
            printf '%s|%s|%s\n' \
                'Work macOS laptop (Rex, no tmux)' \
                'zsh + manual tmux (Rex), atuin/ghostty/mise/nvim/themes, git & agents' \
                'macOS Brewfile, Docker, git_tools & core CLI (no tmux)' ;;
        headless-ssh)
            printf '%s|%s|%s\n' \
                'Remote SSH / headless box' \
                'lean headless-ssh.zsh, manual tmux, atuin/nvim/themes/tmux, git' \
                'Lean CLI tools (nvim, rg, fd, fzf, zoxide, tmux, atuin, starship)' ;;
        cyber-study-lab)
            printf '%s|%s|%s\n' \
                'Study / lab VM (keep host desktop)' \
                'kali-study.zsh appended to ~/.zshrc, manual tmux, private ~/.localrc' \
                'Minimal packages only (zsh, starship)' ;;
        kali-study)
            printf '%s|%s|%s\n' \
                'Kali study VM (compat alias for cyber-study-lab)' \
                'kali-study.zsh appended to ~/.zshrc, manual tmux, private ~/.localrc' \
                'Minimal packages only (zsh, starship)' ;;
        default)
            printf '%s|%s|%s\n' \
                'Classic OS-adaptive profile (backward compatible)' \
                'zsh + auto-tmux, OS-detected configs, git & agents' \
                'Full OS-detected packages & system recipes' ;;
        *)
            printf '%s|%s|%s\n' 'Custom profile' 'custom' 'custom' ;;
    esac
}

# Short 3-5 word intent label for the interactive profile picker rows.
machine_role_menu_desc() {
    case "$1" in
        mac-work)
            printf '%s\n' 'Work macOS laptop (Rex, no tmux)' ;;
        personal-arch)
            printf '%s\n' 'Personal Arch / Hyprland workstation' ;;
        headless-ssh)
            printf '%s\n' 'Remote SSH / headless box' ;;
        cyber-study-lab)
            printf '%s\n' 'Study / lab VM (keep host desktop)' ;;
        kali-study)
            printf '%s\n' 'Kali study VM (compat alias)' ;;
        default)
            printf '%s\n' 'Classic OS-adaptive profile' ;;
        *)
            printf '%s\n' 'Custom profile' ;;
    esac
}

# Compact 3-line live detail card fields for the highlighted profile:
#   shell_detail|home_detail|system_detail
machine_role_detail() {
    case "$1" in
        mac-work)
            printf '%s|%s|%s\n' \
                'zsh/profiles/mac-work.zsh (manual tmux / Rex)' \
                'atuin, ghostty, mise, nvim, themes · git, agents, localrc' \
                'Brewfile, Docker, git_tools & core CLI (no tmux)' ;;
        personal-arch)
            printf '%s|%s|%s\n' \
                'zsh/zshrc.symlink (tmux: auto-attach)' \
                'CLI/desktop configs (opencode on personal) · git, agents' \
                'full CLI + desktop packages, docker/yay & Hyprland recipes' ;;
        headless-ssh)
            printf '%s|%s|%s\n' \
                'zsh/profiles/headless-ssh.zsh (manual tmux)' \
                'atuin, nvim, themes, tmux · git, localrc' \
                'lean CLI (nvim, rg, fd, fzf, zoxide, tmux, atuin, starship)' ;;
        cyber-study-lab)
            printf '%s|%s|%s\n' \
                'zsh/profiles/kali-study.zsh -> ~/.zshrc (manual tmux)' \
                'private ~/.localrc only (keeps host desktop untouched)' \
                'minimal packages only (zsh, starship)' ;;
        kali-study)
            printf '%s|%s|%s\n' \
                'zsh/profiles/kali-study.zsh -> ~/.zshrc (manual tmux)' \
                'private ~/.localrc only (compat alias for cyber-study-lab)' \
                'minimal packages only (zsh, starship)' ;;
        default)
            printf '%s|%s|%s\n' \
                'zsh/zshrc.symlink (tmux: auto-attach)' \
                'OS-detected CLI/desktop configs · git, agents, localrc' \
                'full OS-detected packages & system recipes' ;;
        *)
            printf '%s|%s|%s\n' 'custom shell' 'custom $HOME configs' 'custom system packages' ;;
    esac
}

# Ordered list of selectable roles for the interactive picker.
# Hides `default` on fresh installs unless CURRENT is explicitly `default`.
machine_role_choices() {
    local current="${1:-}"
    local ordered=() candidate
    if linux_distribution_is kali; then
        ordered=(kali-study cyber-study-lab headless-ssh personal-arch mac-work)
    elif [[ $OSTYPE == darwin* ]]; then
        ordered=(mac-work personal-arch headless-ssh cyber-study-lab)
    elif linux_distribution_is arch; then
        ordered=(personal-arch headless-ssh mac-work cyber-study-lab)
    else
        ordered=(personal-arch headless-ssh mac-work cyber-study-lab)
    fi

    local result=()
    if [[ -n "$current" ]]; then
        result+=("$current")
    fi
    for candidate in "${ordered[@]}"; do
        [[ "$candidate" == "$current" ]] && continue
        result+=("$candidate")
    done
    printf '%s\n' "${result[@]}"
}

load_machine_role() {
    local role=$1 identity=$2 operation=${3:-install}
    role_configs=()
    role_packages=()
    role_recipes=()
    role_home_actions=()
    # shellcheck disable=SC2034 # consumed by setup-system when filtering homebrew/Brewfile
    role_brew_exclude=()
    role_required=(zsh starship)
    case "$role" in
        default)
            role_shell=zsh/zshrc.symlink
            role_tmux=auto-attach
            role_configs=(atuin ghostty mise nvim themes tmux)
            if [[ $identity == personal ]]; then role_configs+=(opencode); fi
            if has_hyprland; then role_configs+=(hypr satty waybar wayle wlogout); fi
            role_home_actions=(git agents)
            _load_tools_list_packages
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
        personal-arch)
            role_shell=zsh/zshrc.symlink
            role_tmux=auto-attach
            role_configs=(atuin ghostty mise nvim themes tmux)
            if [[ $identity == personal ]]; then role_configs+=(opencode); fi
            if has_hyprland; then role_configs+=(hypr satty waybar wayle wlogout); fi
            role_home_actions=(git agents)
            _load_tools_list_packages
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
        mac-work)
            role_shell=zsh/profiles/mac-work.zsh
            role_tmux=manual
            role_configs=(atuin ghostty mise nvim themes)
            role_home_actions=(git agents)
            _load_tools_list_packages
            local _filtered_pkgs=() _pkg
            for _pkg in "${role_packages[@]}"; do
                [[ "$_pkg" == "tmux" ]] && continue
                _filtered_pkgs+=("$_pkg")
            done
            role_packages=("${_filtered_pkgs[@]}")
            # shellcheck disable=SC2034
            role_brew_exclude=(tmux)
            role_recipes=(build_tools git_tools go nvm sesh atuin-import zsh-login)
            if [[ $OSTYPE == darwin* ]]; then role_recipes+=(brewfile docker); fi
            ;;
        headless-ssh)
            role_shell=zsh/profiles/headless-ssh.zsh
            role_tmux=manual
            role_configs=(atuin nvim themes tmux)
            role_home_actions=(git)
            role_packages=(curl openssh zsh neovim ripgrep fd fzf zoxide tmux atuin starship)
            role_recipes=(git_tools sesh atuin-import tmux-plugins zsh-login)
            ;;
        cyber-study-lab)
            role_shell=zsh/profiles/kali-study.zsh
            role_tmux=manual
            role_packages=(zsh starship)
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
        local had_brewfile=0 r
        for r in "${role_recipes[@]}"; do [[ $r == brewfile ]] && had_brewfile=1; done
        role_recipes=()
        if (( had_brewfile )) && [[ $OSTYPE == darwin* ]]; then role_recipes+=(brewfile); fi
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
    printf 'System packages: %s\nSystem actions: %s\n' "${role_packages[*]}" "${role_recipes[*]:-none}" | fold -s -w 73
    for tool in "${role_required[@]}"; do
        has_role_tool "$tool" || printf 'Shell setup needs %s. Install it with ./setup-system.\n' "$tool"
    done
}
