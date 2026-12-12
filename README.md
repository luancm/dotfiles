# My Dotfiles

My Zsh, tmux and Neovim setup for Linux and macOS, plus Hyprland on Arch.

## Setup

Use a standalone clone inside your home directory and run the installer as your
regular user. You'll need Bash 4+ on your PATH and Python 3.9+ at
`/usr/bin/python3`. On Linux, bubblewrap and libseccomp isolate the setup scripts.
On Debian-based systems and Arch, `./install` offers to install either if missing.
On macOS, `brew install bash` provides a recent Bash.

```sh
git clone https://github.com/luancm/dotfiles ~/.dotfiles
cd ~/.dotfiles
./install
```

Pick a machine profile and a work or personal identity. The installer shows
what will change in your home before you confirm. It saves your choices in
`~/.config/dotfiles/machine.conf` (under `$XDG_CONFIG_HOME` if set).

```sh
./install --role headless-ssh --preview  # try a profile without applying it
./install --change-profile               # choose another profile
DOTFILES_UI=plain ./install              # use plain text menus
```

Run `./setup-system install` to choose software. Your profile's packages appear
first and are checked. Press Space to change a selection. Move down to **other
packages & recipes** to expand the list, then press Enter to review and choose
**Apply**. **Unavailable here** lists items your host cannot run. Expand the
list to see each item's platform requirement. In the plain menu,
type `more` to browse or enter changes such as `+wget -tmux`. The catalog uses
the shared [package list](lib/tools.list). On macOS, the optional
[Brewfile](homebrew/Brewfile) recipe applies the bundle.

On Kali, `./setup-system install --role kali-study` starts with Neovim, tmux,
ripgrep, fd, fzf, zoxide, Atuin, Zsh, Starship, curl and the OpenSSH client.
Then run `./install --role kali-study` to apply the terminal configs and load
the shell additions from Kali's existing `.zshrc`.

## Updating

If your Arch or macOS checkout predates `setup-system`, run `git pull --ff-only`
in `~/.dotfiles`, then `./install --preview`. The old updater can also run
package upgrades.

Use `./update` to fast-forward the clone and reapply your saved home setup.
Use `./setup-system update` for software upgrades. On Arch this can run a full
`pacman -Syu` even if you select a single package.

## Local config and shortcuts

- Install and update keep `~/.localrc` and its backups private to your account on every profile. The workstation and SSH profiles load settings from this file. See the [example](.localrc.example).
- Set global Node and Java versions in the [mise config](.config/mise/config.toml), then run `mise install`.
- Edit the [Catppuccin templates](themes/) and run `themes/render.sh` with Whiskers installed to regenerate the desktop and CLI colours.
- The tmux prefix is `Ctrl-a`. See the [tmux shortcuts](.config/tmux/tmux-cheatsheet.html) and [Neovim keys](.config/nvim/CHEATSHEET.md).
