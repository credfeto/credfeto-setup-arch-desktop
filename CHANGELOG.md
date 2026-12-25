# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

<!--
Please ADD ALL Changes to the UNRELEASED SECTION and not a specific release
-->

## [Unreleased]
### Security
- Desktop IPv6 uses stable-privacy addresses (NetworkManager), not MAC-based EUI-64
### Added
- clear-nuget-cache script: empties every NuGet local folder so the next restore starts clean
- git clean script: runs git clean -f -d -X in every repo under the current folder, like fetch
- Added .ai-instructions and ai/local/index.md from cs-template standard
- Local firejail override for shellcheck allowing bats/pre-commit fixtures in /run/user/<uid>, /tmp
- Render sshd 14_KeyServer.conf with the machine hostname at install for key server lookups
- Added a system-wide coloured Starship bash prompt with distinct root styling; user configs win
- Added a system-wide shell environment (env vars, aliases, update()) via install.d/shell-environment
- Migrated desktop dev scripts into install.d/dev-scripts; added install.d/git-environment
- Added install.d/configure-pacman enabling ILoveCandy, CheckSpace and VerbosePkgLists
- Disable and purge the baloo file indexer (balooctl6) during install when present
- Set CLAUDE_CODE_TMPDIR to the XDG runtime directory so Claude Code uses the per-session tmpfs
- Extended global git config with rerere, zdiff3, histogram diffs, tag signing and safer defaults
- Added tmux-here command that attaches to (or creates) the tmux session for the current directory
- Added dev-install command to clone tooling repos, install .NET tools and the dev-update timer
- Added network-online command reporting whether NetworkManager or systemd-networkd is connected
- Added a user systemd timer running dev-update after login and every 30 minutes, skipping offline
- Added a required CI check running the bats shell tests on every PR to main
- Added the Credfeto.Build.Dotnet.Server dotnet tool to the tools installed by install-dotnet-tools
- Added a bats test pinning the /usr/share/dotnet symlink layout of install-latest-dotnet (#110)
- Claude Code temp files in the XDG runtime directory are now aged out after 3 days via tmpfiles.d
- install-dotnet-tools installs Credfeto.Changelog.Mcp (changelog-mcp server) and microsoft.sqlpackage
- fetch runs codegraph init where missing and keeps .codegraph out of git via the local exclude
- install-dotnet-tools --reinstall uninstalls and reinstalls manifest tools so they record rollForward
- Added Credfeto.Git.Mcp to the dotnet tools installed by install-dotnet-tools
- Added Credfeto.Build.Node.Server to the dotnet tools installed by install-dotnet-tools
- install: ignore .codegraph in a global git excludes file (core.excludesFile)
- Regression test that install-latest-dotnet removes its temporary files when interrupted by a signal
- install-latest-dotnet clears the NuGet caches first, so restores stop reusing stale packages
### Fixed
- Fixed missing trailing newlines in units/auto-update scripts
- Use sudo when removing root-owned sysctl config files installed by the install script
- Fixed install "hostname: not found" on Arch by using hostnamectl --static, keeping the full hostname
- Fix Starship prompt colours being silently disabled by the bash.bashrc.d PROMPT_COMMAND overwrite
- pre-commit-check fails fast when the branch is behind its upstream or the remote default branch
- pre-commit-check no longer blocks commits as behind right after an unpushed local rebase
- dev-update now waits for network via systemd-networkd-wait-online as well as nm-online
- Stopped shellcheck following sourced system files and fixed stale test fixtures for pre-commit-check
- Removed tracked .idea/.gitignore file that was already in .gitignore
- Clone the claude reference repo from its real owner (git@github.com:dnyw4l3n13/claude.git)
- Dev-scripts now fails when sudo, install or link steps fail instead of leaving broken symlinks
- Install and install.d scripts now fail fast with explicit errors when deployment steps fail
- dev-update no longer lets child processes inherit its run lock, which could block later timer runs
- Install the audit and apparmor packages before enabling auditd and apparmor
- The dev-update timer now gets the ~/.local/bin and .NET PATH and DOTNET_ROOT from bash.bashrc.d
- update-dotnet-sdk no longer deletes global.json before replacing it
- dev-update now starts the dev-update timer once a successful run has released its lock
- dev-scripts now removes dangling /usr/local/bin links into the personal or reference checkout
- dev-install and dev-update now report when neither NetworkManager nor systemd-networkd is running
- fail2ban is now installed before its jail config is copied, fixing install on fresh machines
- configure-network now skips NetworkManager configuration on hosts where NetworkManager isn't running
- install and dev-install now stop up front when run as root or without a systemd user session
- configure-network moves NetworkManager to systemd-resolved before removing dnsmasq
- dev-install and dev-update now refuse a reference clone directory that is not a git clone
- dev-install now fails when another dev-update run holds the lock instead of reporting success
- dev-install and dev-update now run the .NET tool scripts from the reference clone, not PATH
- dev-update timer runs source every bash.bashrc.d section, putting nvm, npm, Go and bun on PATH
- bash.bashrc.d sections no longer print tty output or hook autojump in non-interactive shells
- Shell environment installer and run-dev-update now fail clearly when no shell config sections exist
- Installed config files, units and scripts now get explicit permissions instead of the user's umask
- Shell sections no longer leave a stray iatest variable set in every shell
- Re-sourcing bash.bashrc.d no longer duplicates PATH entries; Go uses the first GOPATH entry's bin
- 70_nvm.sh loads nvm once, completes only interactively and replaces dangling nvm links in NVM_DIR
- The bats test suite no longer corrupts the repository when run from a hook in a linked worktree
- The bats test suite no longer reads the developer's global or system git configuration files
- pacman-sync no longer fails when checkupdates finds no updates; enable-services installs fakeroot
- configure-flatpak: fail when flatpak remotes fails instead of treating it as no flathub remote (#59)
- install-latest-dotnet finds the tool manifest at ~/dotnet-tools.json, fixing re-runs
- The login tests no longer launch the host's real stream script, which could hang the test suite
- install-latest-dotnet builds the new SDK beside the live one and switches with a single rename
- buildtest restores the .NET code-analysis ruleset when the override tool fails or a signal stops it
- install-latest-dotnet cleans up temp files, checks free disk space and takes a system-wide run lock
- benchmark-test-affected and fetch remove their temporary files when a signal stops them
- section_reading test helper now fails on the system directory in a quoted command substitution (#94)
- Dev scripts are installed to a root-owned, world-readable versioned folder for all accounts (#103)
- Dev-scripts keep the current copy when nothing has changed, so long-running scripts keep working
- Old root-owned dev-scripts copies and dev-update snapshots are removed with sudo
- install-latest-dotnet stops instead of installing a partial .NET SDK when files cannot be listed
- dev-update publish takes a lock so two accounts cannot prune each other's snapshots
- dev-scripts and dev-update publish stop early if a real folder blocks their /usr/local link
- dev-scripts removes /usr/local/bin links into a checkout and links to no-longer-executable scripts
- Dev-scripts copy only git-tracked files and skip tracked symlinks, so private files stay private
- Shell environment and sshd drop-ins are deployed only from git-tracked files, skipping symlinks
- Unfinished dev-scripts copies and dev-update snapshots are removed when a run fails or is stopped
- Dev-scripts installs take a run lock and wait up to five minutes instead of failing
- dev-update prunes only its own snapshots, so similarly named repos (claude-2, claude) keep theirs
- Shell environment, sshd drop-ins and dev-scripts refuse to deploy unless run from a git clone top
- dev-update keeps the published snapshot when the committed tree has not changed
- Shell environment, sshd drop-ins and dev-scripts refuse to deploy with unresolved merge conflicts
- Set the .NET environment (DOTNET_ROOT, DOTNET_*, PATH) for all users and session types (#106)
- pacman-sync: add PrivateTmp=yes so checkupdates cannot use a predictable /tmp/checkup-db-0
- dev-update no longer refuses an installer not mentioning --system; only exit codes count (#124)
- auto-update.service now has Wants=network-online.target so it waits for the network
- pacman-sync no longer runs while the machine is offline, avoiding network errors (#97)
- Made the NetworkManager timesyncd dispatcher hook check every command and write atomically
- install-dotnet-tools now always installs from $HOME, so --local tools land in the right place (#116)
- install-dotnet-tools tries every tool, reports failures and exits with an error if any fail (#131)
- update-dotnet-tools now changes to $HOME first, so repo tool manifests are left untouched (#132)
- update-dotnet-tools never leaves a tool uninstalled and exits with an error on any failure (#139)
- Fixed the Flatpak launcher in login matching app ids as patterns, which could launch the wrong app
- fetch --switch-to-main now switches a repo with an unreadable current branch instead of skipping it
- Reload firewalld after configure-network adds permanent rules so they take effect immediately (#61)
- update-dotnet-sdk no longer replaces global.json with an empty file when jq fails
- buildtest, optimise-git, wallpaper, install-fp and the DHCP hook script now fail loudly (#55)
- install-dotnet-tools and dev-update now print usage and exit 0 for --help and -h instead of failing
- 78_socket-cli.sh now opts its out-of-repo source out of shellcheck
- Made units/auto-update/install source lib/common and documented it as a manual opt-in step
- harden-ssh and pacman-hooks now set explicit modes on the key server config and hooks dir (#76)
- Deploy settings/usbguard/99_adb.conf to /etc/usbguard/rules.d in install.d/security-tools
- wallpaper script now fails loudly when copy, link or mkdir of Backgrounds fails; uses --reflink=auto
- optimise-git now continues over every repository, lists failures and exits non-zero if any failed
- pacman -Qq package presence checks no longer leak package names into install output
- Removed em dashes from build script messages and arch-packages guidance; a bats test now checks this
- configure-flatpak derives the flatpak filter path from HOME instead of hardcoding /home/markr (#58)
- The rebase script now pushes with --force-with-lease instead of -f (#141)
- Escape values interpolated into sed in the npm action and install.d/configure-pacman (#87)
- buildtest - clean up publish output folder when interrupted or publish fails (#142)
- Workflows tag required jobs `@@required: merge`, so branch-protection sync runs again
- Bats failures on bash 5.3 under LC_ALL=C (glyph output, inherited SIGINT); bash 5.3 CI job
### Changed
- Refactored install script into named functions for readability and easier future extraction
- Split the monolithic install script into standalone install.d/ scripts sharing lib/common
- Deduplicated die/success/info/warn helpers across settings/scripts/* by sourcing lib/common
- NetworkManager now uses systemd-resolved instead of dnsmasq; old dnsmasq setup is removed
- dev-update now waits for the network before pulling repos and runs update-dotnet-tools
- The update command runs install from the ~/work/reference clone, else the ~/work/personal checkout
- dev-update now clones missing reference repos, fast-forwards them and runs every tooling installer
- The cd aliases, Go section and distro lookup no longer start extra processes, speeding shell start
- Shell script tests now use fakes of nvm, autojump, Go and .NET instead of skipping
- dev-update publishes reference repos as root-owned snapshots and runs their installers with --system
- install-latest-dotnet installs only the .NET 10 and 11 SDKs, no longer 8.0 and 9.0
- install-latest-dotnet now installs and updates all dotnet tools via install/update-dotnet-tools
- Quoted temporary-directory paths in generated bats fake and stub scripts
- Removed duplicate NoNewPrivileges=true from btrfs-scrub.service
- fetch now counts a repo as skipped when its rebase, switch, git state read or codegraph setup fails
- fetch now skips a repo with a rebase, merge, cherry-pick, revert or bisect already in progress
- install/update-dotnet-tools pass --allow-roll-forward so tools record rollForward in the manifest
- The install-dotnet-tools tool list is now sorted alphabetically (ignoring case)
- Failures in wallpaper, fetch and querydb are now reported as warnings on stderr
- Starship bash.bashrc block no longer forks on shell start; shell-prompt replaces a changed block
- Docs: add disable-baloo to the install.d Naming Convention table (#64)
- buildtest and buildcheck now use the shared is_ai_agent helper from lib/common (#53)
- CI - the shell-tests workflow now caches the nvm checkout keyed on the pinned NVM_COMMIT (#90)
- Shell sections read system paths via an overridable CREDFETO_TEST_ROOT prefix for tests (#91)
- Docs: document the CREDFETO_TEST_ROOT test-prefix rule for shell sections (#91)
- The shell test report now names the bats test running when bats timed out or crashed (#92)
- Test helper ensure_fake_bin_dir keeps empty PATH entries
- Documented why the SSH key server URL uses the full host name
- Bats tests no longer skip; missing prerequisites fail naming them and root guards use fakes
- Bats suites pin git, locale, shell, XDG, Go and dotnet machine state, guarded by tests (#88)
- Bats test suite runs faster: each file now finishes under 60s, with no fixed sleeps (#189)
- Disable topgrade claude and claude marketplace steps
### Deprecated
### Removed
- Removed unreferenced settings/sysctl/hetzner reference copies (nothing installed them)
- Removed yay and paru AUR helpers from install script; direct AUR package installs are prohibited
- Removed dead ~/work/personal/scripts/* PATH entries from the shell environment config
- install-dotnet-tools no longer installs PowerShell as a dotnet tool
- Removed install-network-manager-dhcp-hook, duplicated by install.d/configure-network - #56
### Deployment Changes

<!--
Releases that have at least been deployed to staging, BUT NOT necessarily released to live.  Changes should be moved from [Unreleased] into here as they are merged into the appropriate release branch
-->

## [0.0.0] - Project created