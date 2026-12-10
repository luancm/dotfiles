# My Dotfiles

This is a simple dotfile for my basic setup

## Dependencies

Run `./install` to select a machine role and configure your home. Use
`./setup-system` separately to install software. Home setup requires Bash 4+
on PATH, system Python 3.9+, and a standalone checkout inside your account
home. On Linux it also uses bubblewrap and libseccomp. On macOS it uses the
system sandbox and needs a newer Bash on PATH, for example Homebrew Bash.
Bash owns the menus, roles and system recipes. The Python helper runs Git
and optional hooks in isolation and applies the selected home changes.

The default role offers these tools when compatible with the host.

Core:
- zsh
- starship (prompt)
- antidote (plugin manager)
- ripgrep, fd (search, used by fzf and Neovim/Telescope)
- luarocks, wget (Neovim plugin tooling)
- go, mise (toolchains; mise manages Node and Java, see below)

Optional:
- yay (who doesn't like yogurt?)
- ssh-keygen (openssh)
- xclip (I like pbcopy and pbpaste 😂)
- FiraCode Nerd Font (the one font the configs use; Arch `ttf-firacode-nerd`, macOS cask `font-fira-code-nerd-font`)
- fzf (fuzzy search for files and scripted pickers; Ctrl-T / sesh)
- atuin (SQLite shell history on Ctrl-R; local by default, optional sync)
- tmux (terminal multiplexer; ships with [TPM](https://github.com/tmux-plugins/tpm) and a Catppuccin status bar)
- zoxide (smarter `cd`; adds `z`/`zi`)
- sesh (fzf-powered tmux session manager; `prefix + T` inside tmux)
- Wayle (bar; replaces Waybar on Hyprland/Linux)
- Vicinae (app launcher and clipboard history on Hyprland/Linux; replaces Walker and cliphist)

On macOS, select `brewfile` in `./setup-system install` to install the Brewfile.
Homebrew uses your configured cask destination, including `~/Applications`.

Add plain packages for the default role to `lib/tools.list`. Register extra
setup steps in `lib/machine_role.sh` and put their Bash recipes in
`lib/dependencies/`. For example, `atuin-import` offers to import shell
history. Release downloads for Starship, sesh, delta, difftastic, lazygit,
Go and the nvm installer use the checksums in `lib/versions.env`.

### Node and Java (mise)

[mise](https://mise.jdx.dev) sets the Node and Java versions. Global versions
are in `.config/mise/config.toml` (Node LTS, Temurin 25). In a project, mise
also reads `.nvmrc`, `.node-version`, `.java-version` and `.sdkmanrc`.

When mise is not installed, the shell uses nvm and sdkman (both lazy-loaded)
as before. To move to mise: install it, run `mise install`, then remove the
nvm and sdkman lines from `~/.localrc` and `~/.zshrc`.

### Themes

The Hyprland, Waybar, wlogout, Ghostty, Wayle and ReGreet colours come from
one Catppuccin palette. The templates are in `themes/*.tera`; the flavor is set
in `themes/render.sh`. After you change a template, run the script (needs
[whiskers](https://github.com/catppuccin/whiskers/releases)) and commit the
generated files:

```shell
themes/render.sh          # write the generated files
themes/render.sh --check  # CI: fail if a generated file is out of date
```

### tmux

Config lives at `~/.config/tmux/tmux.conf`. The prefix is `C-a` (press `C-a a` to pass through nested/SSH tmux).
On first launch press `prefix + I` to install plugins via TPM.

The default role auto-attaches interactive Zsh terminals to tmux when available.
Kali study leaves tmux manual, including over SSH.

Aliases: `tma`, `tmat`, `tms`, `tml`, `tmk`, `tmm`.

## Shared agent configuration

Cross-agent guidance (`~/.agents/AGENTS.md`) and skills (`~/.agents/skills`) are owned by `~/.agents`. Each tool gets only symlinks to that source:

| Tool | Guidance | Skills |
| --- | --- | --- |
| Claude Code | `~/.claude/CLAUDE.md` | `~/.claude/skills` (one link; one link per skill if it is a real folder) |
| Codex | `~/.codex/AGENTS.md` | one link per skill in `~/.codex/skills/` |
| opencode | `~/.config/opencode/AGENTS.md` | reads `~/.agents/skills` itself |
| Cursor | no global file (user rules are in Settings) | reads `~/.agents/skills` itself |

The default role refreshes agent links when enabled and when the shared
configuration exists. Private hooks are a separate opt-in during home setup.
With hooks enabled, `./update` stages a fast-forward of both the public and
private clones before running the private `update` hook (or `install` as a
fallback). The hook reads the incoming revisions through `$DOTFILES` and
`$DOTFILES_PRIVATE`. Links it creates point to the permanent checkout paths.
If either pull or the hook fails, both clones keep their previous revision.

## Setting up a machine

```shell
git clone https://github.com/luancm/dotfiles ~/.dotfiles
cd ~/.dotfiles
./install
```

Choose the machine role and work/personal identity before applying. The
identity controls integrations. Existing machines without a saved role use
`default`. On Kali, choose `kali-study` for the shared Zsh editing keys and
Starship prompt after Kali’s own shell setup. Its package selection is Zsh
and Starship. Its config selection leaves the desktop in place.

Keep managed folders inside your account home until `./install` or `./update`
finishes. For example, wait for the command to exit before moving `~/.config`
to another location. A container that deliberately shares your home will see
updates to those files. Linux home setup checks the invoking process's mount
table and stops if another mount exposes home files at a path outside the home.

The preview lists missing tools and managed paths, including repo-owned links
that a narrower role will remove. A missing shell prerequisite defers shell
activation. After installing it, run home setup again. Home setup preserves
other lines in `~/.zshrc`.

Press Enter to keep the capitalized choice at a prompt. On an existing work
Mac, the Git option reapplies global aliases and defaults and keeps your
configured author name and email. The SSH option creates `~/.ssh/id_ed25519`
and its public key only when both are missing. The private script option runs
your private checkout’s executable `install` or `update` script. SSH key
creation and private scripts are off unless you select them.

```shell
./install --preview                   # show the current selection
./install --role kali-study --preview # inspect the Kali selection
./install --yes                       # apply saved choices or defaults
./install --forget-answers            # review a reset before applying it
./setup-system                        # choose Install or Update, then actions
```

Choices are saved in `~/.config/dotfiles/machine.conf` (under
`$XDG_CONFIG_HOME` when configured). The home installer does not uninstall
software when the role changes.

## Updating an existing installation

For the **first update** on Arch or Mac, fast-forward the standalone clone
inside your account home using Git. The old updater can run package and host
setup. From the clone, run:

```shell
git fetch
git merge --ff-only '@{upstream}'
./install --preview
```

Once the new entry points are present, use `./update` for a fast-forward and
home config refresh with the saved role and identity. Use `./setup-system`
separately for Arch packages or services and Mac Brewfile installs or upgrades.

On macOS, use the final HTTPS clone URL for your remote. The updater resolves
that hostname and passes its addresses to Git for the fetch. A redirect to
another hostname may require updating the remote URL.

On Kali, selecting Starship in `./setup-system update` refreshes a release
installation at `~/.local/bin/starship` using the pinned archive and checksum.
The preview shows the version and destination. An apt-managed installation
uses the scoped apt upgrade.

### Arch system upgrades

Run `./setup-system update --preview` to see the scope. On Arch, choosing Update
and selecting a package such as Zsh offers `sudo pacman -Syu`. This upgrades
installed packages from the configured pacman repositories, including the kernel
when an update is available. Press Enter to decline. Starting the upgrade
requires separate confirmation, and pacman shows the transaction before
installation.

## Testing

CI (`.github/workflows/ci.yml`) runs these checks on each push and pull request:

```shell
test/lint.sh            # shellcheck (warning level) + zsh -n
test/unit.sh            # offline helper tests in temporary HOMEs (bash 4+)
test/install-smoke.sh   # Arch/Kali home install and update in Linux namespaces
```

The Linux smoke harness needs unprivileged user namespaces, bubblewrap,
libseccomp, strace, git, Bash, Zsh, tmux and Starship. It uses disposable home
directories and a local Git remote. Set `KALI_ZSHRC` to test a specific Kali
startup file. CI uses a pinned copy of Kali’s shipped `/etc/skel/.zshrc`.

The native macOS job also runs `./update` against GitHub over HTTPS in a
disposable account and checks the fetched revision.

## Machine-specific config

`~/.zshrc` is a local file. The default role sources `zsh/zshrc.symlink`.
Tools that append to `~/.zshrc` (locstat, sdkman) write to this local file, not
into the repo. Keep their blocks below the source line.

On Linux, `~/.config/hypr/hyprland.lua` is a local stub too. It loads the
tracked `.config/hypr/main.lua`. When Hyprland writes its autogenerated file
there after a parse error, the next home setup restores the loader.

Anything that should not be tracked in the repo (work env vars, host-specific
PATH entries) goes in `~/.localrc`, which is sourced from the zshrc if present.
`./install` creates it from `.localrc.example` and keeps it private
(`chmod go-rwx`). Do not export secrets there; read them when a command needs
them.

Machine-only opencode settings (for example a folder it may read without a
prompt) go in an untracked JSON file. opencode merges it over the tracked
config when `~/.localrc` has `export OPENCODE_CONFIG=~/.config/opencode/local.json`.

New shells start quietly. Set `DOTFILES_VERBOSE=1` to see the start-up steps.

On macOS, list Homebrew packages to skip during `./setup-system update` in
`homebrew/exclude.local`, one substring per line. The file is gitignored.

When you add a machine, read [docs/chezmoi-evaluation.md](docs/chezmoi-evaluation.md)
before you extend the installer. It lists when to move to chezmoi and how this
repository maps to it.
