# Work macOS shell configuration (profile: mac-work).
# Loads the full dotfiles zshrc while keeping tmux manual (e.g. for Rex).
export DOTFILES="${${(%):-%x}:A:h:h:h}"
_dotfiles_had_no_auto_tmux=${+NO_AUTO_TMUX}
_dotfiles_prev_no_auto_tmux=${NO_AUTO_TMUX-}
NO_AUTO_TMUX=1
source "$DOTFILES/zsh/zshrc.symlink"
if (( _dotfiles_had_no_auto_tmux )); then
  NO_AUTO_TMUX=$_dotfiles_prev_no_auto_tmux
else
  unset NO_AUTO_TMUX
fi
unset _dotfiles_had_no_auto_tmux _dotfiles_prev_no_auto_tmux
