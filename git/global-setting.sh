#!/usr/bin/env bash
# Look outside a repository so a worktree-specific include cannot enable a
# global setting. During setup, Git writes to a staged copy of .gitconfig.
# Also read the account's originals so relative includes resolve in place.
has_global_git_setting() (
  cd / || return 1
  git config --global --includes --get "$1" >/dev/null && return 0
  [[ -n ${DOTFILES_GIT_STAGE:-} ]] || return 1
  unset GIT_CONFIG_GLOBAL
  git config --includes --get "$1" >/dev/null
)
