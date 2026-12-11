#!/usr/bin/env bash

source "$DOTFILES/lib/io_handlers.sh"
# shellcheck source=lib/platform.sh
source "$DOTFILES/lib/platform.sh"

# A pacman or yay executable can also be present on an APT host.
if has_arch_pacman; then
    if command -v yay >/dev/null; then
        PKG_MANAGER="yay"
        PKG_INSTALL="yay -S --needed --noconfirm"
        PKG_CHECK="yay -Qi"
    else
        PKG_MANAGER="pacman"
        PKG_INSTALL="sudo pacman -S --needed --noconfirm"
        PKG_CHECK="pacman -Qi"
    fi
elif command -v apt > /dev/null; then
    PKG_MANAGER="apt"
    PKG_INSTALL="sudo DEBIAN_FRONTEND=noninteractive apt install -y"
    PKG_CHECK="dpkg -s"
elif command -v brew > /dev/null; then
    PKG_MANAGER="brew"
    PKG_INSTALL="brew install"
    PKG_CHECK="brew ls --versions"
else
    PKG_MANAGER=""
    PKG_INSTALL=""
    PKG_CHECK=""
fi

# Once-per-run apt update marker.
_DOTFILES_APT_UPDATED_FLAG="${TMPDIR:-/tmp}/dotfiles-apt-updated-$$"

get_package_name() {
    local package=$1

    case "$PKG_MANAGER" in
        apt)
            case "$package" in
                openssh) echo "openssh-client" ;;
                fd) echo "fd-find" ;;
                *) echo "$package" ;;
            esac
            ;;
        *)
            echo "$package"
            ;;
    esac
}

is_package_available() {
    local package=$1
    local distro_package
    distro_package=$(get_package_name "$package")

    case "$PKG_MANAGER" in
        apt)
            # A new machine (or container) can have no package lists yet.
            _ensure_apt_updated
            apt-cache show "$distro_package" &>/dev/null
            ;;
        yay)
            yay -Si "$distro_package" &>/dev/null
            ;;
        pacman)
            pacman -Si "$distro_package" &>/dev/null
            ;;
        brew)
            brew info --json=v2 "$distro_package" &>/dev/null || brew info "$distro_package" &>/dev/null
            ;;
        *)
            return 1
            ;;
    esac
}

is_installer_available() {
    [[ -n "$PKG_MANAGER" ]]
}

is_package_installed() {
    local package=$1
    local distro_package
    distro_package=$(get_package_name "$package")
    $PKG_CHECK $distro_package > /dev/null 2>&1
}

_ensure_apt_updated() {
    if [[ "$PKG_MANAGER" != "apt" ]]; then
        return 0
    fi
    if [[ -f "$_DOTFILES_APT_UPDATED_FLAG" ]]; then
        return 0
    fi
    log_info "Updating apt package index (once this run)..."
    sudo apt update -qq
    : > "$_DOTFILES_APT_UPDATED_FLAG"
}

# Debian-family packages ship fdfind. Give plugins and shell subprocesses the
# usual executable name without replacing a user's command or dangling link.
ensure_fd_command() {
    local dest=$HOME/.local/bin/fd executable
    [[ $PKG_MANAGER == apt ]] || return 0
    if type -P fd >/dev/null || [[ -e $dest || -L $dest ]]; then return 0; fi
    executable=$(type -P fdfind) || return 0
    mkdir -p -- "$HOME/.local/bin" || return 1
    if ln -sT -- "$executable" "$dest"; then
        log_info "Linked ~/.local/bin/fd to $executable"
    elif [[ ! -e $dest && ! -L $dest ]]; then
        return 1
    fi
}

install_package() {
    local package=$1
    local distro_package
    distro_package=$(get_package_name "$package")

    if [[ -z "$PKG_MANAGER" ]]; then
        log_warn "No supported package manager found."
        return 1
    fi

    if ! is_package_available "$package"; then
        log_warn "Package '$package' is not available in $PKG_MANAGER repositories."
        log_info "You may need to install it manually."
        # The system wizard can still install the remaining selections.
        return 2
    fi

    log_info "Installing $distro_package using $PKG_MANAGER..."
    _ensure_apt_updated

    # shellcheck disable=SC2086
    $PKG_INSTALL "$distro_package" || return 1
    if [[ $package == fd ]]; then ensure_fd_command; fi
}
