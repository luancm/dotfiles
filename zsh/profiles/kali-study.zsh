# Loaded at the end of Kali's own ~/.zshrc.
export DOTFILES="${${(%):-%x}:A:h:h:h}"
source "$DOTFILES/lib/machine_profile.sh"
_dotfiles_identity=$(machine_profile) || _dotfiles_identity=unknown
source "$DOTFILES/zsh/profiles/zprofile-${_dotfiles_identity}.zsh"
unset _dotfiles_identity
source "$DOTFILES/zsh/base_keybinds.zsh"
if (( $+commands[starship] )); then
  export STARSHIP_CONFIG="$DOTFILES/zsh/starship/starship.toml"
  eval "$(starship init zsh)"
fi
