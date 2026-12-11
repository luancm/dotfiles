# Lean remote/SSH shell configuration (profile: headless-ssh).
# Keeps startup fast and leaves tmux manual (no auto-attach).
export DOTFILES="${${(%):-%x}:A:h:h:h}"

# Identity-specific shell hooks (work/personal/unknown).
source "$DOTFILES/lib/machine_profile.sh"
_dotfiles_identity=$(machine_profile) || _dotfiles_identity=unknown
if [[ -r "$DOTFILES/zsh/profiles/zprofile-${_dotfiles_identity}.zsh" ]]; then
  source "$DOTFILES/zsh/profiles/zprofile-${_dotfiles_identity}.zsh"
fi
unset _dotfiles_identity

# Shared editing keybinds.
source "$DOTFILES/zsh/base_keybinds.zsh"

# Optional fast CLI helpers when installed.
export PATH="$HOME/.local/bin:$PATH"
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

# Machine-local overrides.
[[ -r "$HOME/.localrc" ]] && source "$HOME/.localrc"
