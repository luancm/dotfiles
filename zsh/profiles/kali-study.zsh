# Loaded at the end of Kali's own ~/.zshrc.
export DOTFILES="${${(%):-%x}:A:h:h:h}"
typeset -U path
path=("$HOME/.local/bin" "${path[@]}")
source "$DOTFILES/lib/machine_profile.sh"
_dotfiles_identity=$(machine_profile) || _dotfiles_identity=unknown
source "$DOTFILES/zsh/profiles/zprofile-${_dotfiles_identity}.zsh"
unset _dotfiles_identity
source "$DOTFILES/zsh/base_keybinds.zsh"
if (( $+commands[zoxide] )); then
  eval "$(zoxide init zsh)"
fi
if (( $+commands[atuin] )); then
  eval "$(atuin init zsh --disable-up-arrow)"
fi
_dotfiles_starship=${commands[starship]:-}
if [[ ! -x $_dotfiles_starship ]]; then
  _dotfiles_starship=$HOME/.local/bin/starship
fi
if [[ -f $_dotfiles_starship && -x $_dotfiles_starship ]]; then
  export STARSHIP_CONFIG="$DOTFILES/zsh/starship/starship.toml"
  eval "$("$_dotfiles_starship" init zsh)"
fi
unset _dotfiles_starship
