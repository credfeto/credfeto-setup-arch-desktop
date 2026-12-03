#!/usr/bin/env bats
# Regression tests for how install.d/shell-environment deploys its files.
# The script runs end to end against the fake sudo from test_helper, which
# logs each privileged command line and never runs it, so the deployments are
# asserted from that log without touching /etc/profile.d or
# /etc/bash.bashrc.d on the host.

bats_require_minimum_version 1.5.0

load test_helper

SHELL_ENVIRONMENT="${REPO_DIR}/install.d/shell-environment"

setup() {
    export HOME="${BATS_TEST_TMPDIR}/home"
    mkdir -p "${HOME}"
}

# Runs shell-environment against the fake sudo, then writes every file
# deployment it made (each `install` other than the directory creation) to
# ${BATS_TEST_TMPDIR}/deployments, one "<mode> <source> <target>" line each.
run_shell_environment() {
    setup_fake_sudo pacman systemctl
    run "${SHELL_ENVIRONMENT}"
    [ "${status}" -eq 0 ]
    grep '^sudo install ' "${FAKE_BIN_LOG}" | grep -v '^sudo install -d ' | sed -E 's/^sudo install -m ([^ ]+) /\1 /' > "${BATS_TEST_TMPDIR}/deployments"
}

# Prints the "<source> <target>" pair every file in settings/<dir> must be
# deployed as, once for each target directory given.
# Usage: expected_deployments <dir> <target-dir> [<target-dir> ...]
expected_deployments() {
    local _dir="$1" _source _target
    shift
    for _source in "${REPO_DIR}/settings/${_dir}"/*; do
        for _target in "$@"; do
            printf '%s %s\n' "${_source}" "${_target}/$(basename "${_source}")"
        done
    done
}

@test "shell-environment deploys no file with cp" {
    # cp gives the destination the *source* file's mode when the destination
    # does not already exist. The working tree is checked out under the
    # user's umask (027 for the reporter), so every deployed file landed as
    # 0640 root:root and no ordinary user could source it. install -m sets
    # the mode explicitly instead, independent of both the checkout mode and
    # of whether the destination happened to exist.
    run ! grep -q 'sudo cp ' "${SHELL_ENVIRONMENT}"
}

@test "shell-environment deploys every file world-readable, with an explicit mode" {
    # 0644, not the 0640 these files used to land as: /etc/profile.d and
    # /etc/bash.bashrc.d are sourced by every user's shell, not just root's.
    run_shell_environment
    [ -s "${BATS_TEST_TMPDIR}/deployments" ]
    run ! grep -vE '^0644 [^ ]+ [^ ]+$' "${BATS_TEST_TMPDIR}/deployments"
}

@test "shell-environment deploys exactly the files under settings/shell-env and settings/bash.bashrc.d, each to its tier" {
    # Compared against the directory listings, so a file added to either
    # directory is deployed without editing the script, and nothing else is.
    run_shell_environment
    expected="$(
        {
            expected_deployments shell-env /etc/profile.d /etc/bash.bashrc.d
            expected_deployments bash.bashrc.d /etc/bash.bashrc.d
        } | sort
    )"
    actual="$(cut -d' ' -f2- "${BATS_TEST_TMPDIR}/deployments" | sort)"
    [ "${actual}" = "${expected}" ]
}

# Copies shell-environment, lib/common and both settings directories into a
# checkout-shaped tree under the test dir, so a test can remove files from it.
# The tree is a git repo with everything in it tracked, as shell-environment
# deploys only tracked files; a file a test adds afterwards stays untracked.
# Prints the tree's root.
setup_shell_environment_tree() {
    local _root="${BATS_TEST_TMPDIR}/checkout"
    mkdir -p "${_root}/install.d" "${_root}/lib" "${_root}/settings"
    cp "${SHELL_ENVIRONMENT}" "${_root}/install.d/"
    cp "${REPO_DIR}/lib/common" "${_root}/lib/"
    cp -r "${REPO_DIR}/settings/shell-env" "${REPO_DIR}/settings/bash.bashrc.d" "${REPO_DIR}/settings/user-tmpfiles.d" "${_root}/settings/"
    git init --quiet "${_root}"
    git -C "${_root}" add -A
    printf '%s\n' "${_root}"
}

@test "shell-environment deploys only tracked files, leaving out an untracked one beside them" {
    local _root
    _root="$(setup_shell_environment_tree)"
    printf 'export SECRET=1\n' > "${_root}/settings/shell-env/99_untracked.sh"
    printf 'export SECRET=1\n' > "${_root}/settings/bash.bashrc.d/99_untracked.sh"
    setup_fake_sudo pacman systemctl
    run "${_root}/install.d/shell-environment"
    [ "${status}" -eq 0 ]
    assert_fake_called "^sudo install -m 0644 ${_root}/settings/shell-env/[^ ]+\\.sh /etc/profile\\.d/"
    assert_fake_called "^sudo install -m 0644 ${_root}/settings/bash.bashrc.d/[^ ]+\\.sh /etc/bash\\.bashrc\\.d/"
    refute_fake_called '99_untracked\.sh'
}

@test "shell-environment dies, deploying nothing, when its tree is not a checkout but sits inside another repo" {
    local _root
    _root="$(setup_shell_environment_tree)"
    rm -rf "${_root}/.git"
    # An enclosing repo that tracks the whole tree, as a dotfiles repo in
    # $HOME might; listing through it would deploy what it tracks.
    git init --quiet "${BATS_TEST_TMPDIR}"
    git -C "${BATS_TEST_TMPDIR}" add "${_root}"
    setup_fake_sudo pacman systemctl
    run "${_root}/install.d/shell-environment"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"${_root} is not a git checkout; run install from a git clone of this repository"* ]]
    [[ "${output}" != *"Failed to list"* ]]
    # Checked before anything at all is installed, not just the files.
    refute_fake_called '^sudo '
}

@test "shell-environment dies, deploying nothing, while its checkout has unresolved merge conflicts" {
    local _root
    _root="$(setup_shell_environment_tree)"
    local _conflicted
    _conflicted="$(cd "${_root}" && git ls-files 'settings/shell-env/*.sh' | head -1)"
    make_merge_conflict "${_root}" "${_conflicted}"
    setup_fake_sudo pacman systemctl
    run "${_root}/install.d/shell-environment"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"${_root} has unresolved merge conflicts; resolve them or abort the merge, then re-run"* ]]
    refute_fake_called '^sudo '
}

@test "shell-environment skips a tracked symlink, warning, and never deploys what it points at" {
    local _root
    _root="$(setup_shell_environment_tree)"
    printf 'export SECRET=1\n' > "${BATS_TEST_TMPDIR}/private.sh"
    ln -s "${BATS_TEST_TMPDIR}/private.sh" "${_root}/settings/shell-env/99_link.sh"
    git -C "${_root}" add settings/shell-env/99_link.sh
    setup_fake_sudo pacman systemctl
    run "${_root}/install.d/shell-environment"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Not deploying ${_root}/settings/shell-env/99_link.sh: it is a symlink"* ]]
    refute_fake_called '99_link\.sh'
    assert_fake_called "^sudo install -m 0644 ${_root}/settings/shell-env/[^ ]+\\.sh /etc/profile\\.d/"
}

@test "shell-environment fails when the shell config files cannot be listed" {
    local _root
    _root="$(setup_shell_environment_tree)"
    setup_fake_sudo pacman systemctl
    fail_git_for ' ls-files -- '
    run "${_root}/install.d/shell-environment"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to list the shell config files in ${_root}/settings/shell-env"* ]]
    refute_fake_called '^sudo install -m '
}

@test "shell-environment fails when settings/shell-env holds no files to deploy" {
    local _root
    _root="$(setup_shell_environment_tree)"
    rm "${_root}/settings/shell-env"/*.sh
    setup_fake_sudo pacman systemctl
    run "${_root}/install.d/shell-environment"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"No shell config files found in ${_root}/settings/shell-env"* ]]
    [[ "${output}" != *"Shell environment installed"* ]]
}

@test "shell-environment fails when settings/bash.bashrc.d is missing" {
    local _root
    _root="$(setup_shell_environment_tree)"
    rm -r "${_root}/settings/bash.bashrc.d"
    setup_fake_sudo pacman systemctl
    run "${_root}/install.d/shell-environment"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"No shell config files found in ${_root}/settings/bash.bashrc.d"* ]]
    [[ "${output}" != *"Shell environment installed"* ]]
}

# ── Claude Code temp file age-out ────────────────────────────────────────────
# The rule goes under the user's home, which setup points at the test's
# temporary directory, so install runs for real and the result is read back.

@test "the Claude Code tmpfiles rule ages out files under the runtime dir's claude-<uid> after 3 days" {
    [ "$(cat "${REPO_DIR}/settings/user-tmpfiles.d/claude.conf")" = 'e %t/claude-%U - - - 3d' ]
}

@test "shell-environment deploys the Claude Code tmpfiles rule as 0644, whatever the umask and the mode of a rule already there" {
    local _rule="${HOME}/.config/user-tmpfiles.d/claude.conf"
    mkdir -p "${_rule%/*}"
    printf 'stale\n' > "${_rule}"
    chmod 0600 "${_rule}"
    umask 027
    run_shell_environment
    [ "$(stat -c '%a' "${_rule}")" = 644 ]
    cmp -s "${REPO_DIR}/settings/user-tmpfiles.d/claude.conf" "${_rule}"
}

@test "shell-environment creates the user-tmpfiles.d directory for the Claude Code tmpfiles rule when it is missing" {
    local _rule="${HOME}/.config/user-tmpfiles.d/claude.conf"
    [ ! -e "${HOME}/.config" ]
    run_shell_environment
    cmp -s "${REPO_DIR}/settings/user-tmpfiles.d/claude.conf" "${_rule}"
}

@test "shell-environment enables the user's systemd-tmpfiles-clean timer, after deploying the rule it applies" {
    # The fake systemctl logs whether the rule was there when it was called.
    replace_fake systemctl <<EOF
#!/bin/sh
[ -f "${HOME}/.config/user-tmpfiles.d/claude.conf" ] && echo 'rule deployed' >> "\${FAKE_BIN_LOG}"
printf 'systemctl %s\n' "\$*" >> "\${FAKE_BIN_LOG}"
EOF
    setup_fake_sudo pacman
    run "${SHELL_ENVIRONMENT}"
    [ "${status}" -eq 0 ]
    [ "$(grep -A1 '^rule deployed$' "${FAKE_BIN_LOG}" | tail -1)" = 'systemctl --user enable --now systemd-tmpfiles-clean.timer' ]
    assert_fake_called '^systemctl --user enable --now systemd-tmpfiles-clean\.timer$'
    [[ "${output}" == *"Shell environment installed"* ]]
}

@test "shell-environment dies, naming the rule, when the Claude Code tmpfiles rule cannot be deployed" {
    # A file where the directory should be makes install fail.
    mkdir -p "${HOME}/.config"
    : > "${HOME}/.config/user-tmpfiles.d"
    setup_fake_sudo pacman systemctl
    run "${SHELL_ENVIRONMENT}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to install ${HOME}/.config/user-tmpfiles.d/claude.conf"* ]]
    [[ "${output}" != *"Shell environment installed"* ]]
    refute_fake_called '^systemctl '
}

@test "shell-environment dies when the systemd-tmpfiles-clean timer cannot be enabled" {
    setup_fake_sudo pacman systemctl
    run env FAKE_EXIT_systemctl=1 "${SHELL_ENVIRONMENT}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to enable systemd-tmpfiles-clean.timer"* ]]
    [[ "${output}" != *"Shell environment installed"* ]]
}

# ── update ───────────────────────────────────────────────────────────────────
# Only the install-selection helper is exercised: update() itself runs the
# real system package manager.

# Creates a stub install script under $HOME/work/<tree> that echoes which
# tree it came from.
make_setup_install() {
    local _dir="${HOME}/work/$1/credfeto-setup-arch-desktop"
    mkdir -p "${_dir}"
    printf '#!/bin/sh\necho "%s install ran"\n' "$1" > "${_dir}/install"
    chmod +x "${_dir}/install"
}

run_update_setup_install() {
    # shellcheck source=../settings/bash.bashrc.d/95_update.sh disable=SC1091
    source "${REPO_DIR}/settings/bash.bashrc.d/95_update.sh"
    run _update_setup_arch_desktop
}

@test "update runs the reference clone's install when it exists" {
    make_setup_install reference
    make_setup_install personal

    run_update_setup_install
    [ "${status}" -eq 0 ]
    [ "${output}" = "reference install ran" ]
}

@test "update falls back to the personal checkout's install without a reference clone" {
    make_setup_install personal

    run_update_setup_install
    [ "${status}" -eq 0 ]
    [ "${output}" = "personal install ran" ]
}

@test "update runs no install when neither checkout exists" {
    run_update_setup_install
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
}

# ── interactive-only bash.bashrc.d sections ─────────────────────────────────
# /etc/bash.bashrc sources bash.bashrc.d in interactive shells, and
# run-dev-update sources it non-interactively, so each interactive-only part
# is checked in both kinds of shell.

# Clears the settings 00_shell-options.sh turns on and gives PROMPT_COMMAND an
# existing hook, sources the section, then prints what it left behind.
# shellcheck disable=SC2016
SHELL_OPTIONS_SCRIPT='
shopt -u checkwinsize histappend
PROMPT_COMMAND=(existing_hook)
. "$1/00_shell-options.sh"
shopt -q checkwinsize && echo checkwinsize
shopt -q histappend && echo histappend
printf "PROMPT_COMMAND=%s\n" "${PROMPT_COMMAND[@]}"
'

@test "00_shell-options.sh in an interactive shell with no terminal sets the window and history options and appends to PROMPT_COMMAND, without calling stty" {
    setup_fake_bin stty
    # PATH is passed on so the shell finds the fake stty.
    run_section_shell PATH="${PATH}" interactive "${SHELL_OPTIONS_SCRIPT}"
    [ "${status}" -eq 0 ]
    [ "${output}" = $'checkwinsize\nhistappend\nPROMPT_COMMAND=existing_hook\nPROMPT_COMMAND=history -a' ]
    refute_fake_called '^stty'
}

@test "00_shell-options.sh in an interactive shell with no terminal reports no stty or bind failure" {
    # No fake here: the real stty fails when stdin is not a terminal.
    run_section_shell interactive "${SHELL_OPTIONS_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${stderr}" != *stty* ]]
    [[ "${stderr}" != *bind* ]]
}

@test "00_shell-options.sh in an interactive shell on a terminal frees ctrl-S" {
    require_command script
    setup_fake_bin stty
    local _script_file="${BATS_TEST_TMPDIR}/shell-options-script"
    printf '%s\n' "${SHELL_OPTIONS_SCRIPT}" > "${_script_file}"
    # script gives the shell a pseudo-terminal as its stdin.
    run script -qec "$(printf 'bash --norc --noprofile +m -i %q %q' "${_script_file}" "${SECTIONS_DIR}")" /dev/null < /dev/null
    [ "${status}" -eq 0 ]
    [[ "${output}" == *checkwinsize*histappend*'PROMPT_COMMAND=history -a'* ]]
    assert_fake_called '^stty -ixon$'
}

@test "00_shell-options.sh in a non-interactive shell leaves the shell options, PROMPT_COMMAND and the terminal alone" {
    setup_fake_bin stty
    # PATH is passed on so the shell would find the fake stty.
    run_section_shell PATH="${PATH}" non-interactive "${SHELL_OPTIONS_SCRIPT}"
    [ "${status}" -eq 0 ]
    [ "${output}" = 'PROMPT_COMMAND=existing_hook' ]
    refute_fake_called '^stty'
}

@test "00_shell-options.sh leaves no interactive-test variable behind in either kind of shell" {
    # The interactive check is made in place, so nothing is kept to hold its
    # answer. The first source in the shell, so no other section can have set
    # the name.
    # shellcheck disable=SC2016
    local _script='. "$1/00_shell-options.sh"; echo "iatest=${iatest-unset}"'
    setup_fake_bin stty
    run_section_shell PATH="${PATH}" interactive "${_script}"
    [ "${status}" -eq 0 ]
    [ "${output}" = 'iatest=unset' ]
    run_section_shell PATH="${PATH}" non-interactive "${_script}"
    [ "${status}" -eq 0 ]
    [ "${output}" = 'iatest=unset' ]
}

# ── LINUX_DISTRIBUTION from os-release ───────────────────────────────────────

# Sources 00_shell-options.sh between two readings of the shell's own
# /proc/<pid>/stat, taken with read so that taking them starts nothing, then
# prints LINUX_DISTRIBUTION, how it is declared and the change in field 11,
# the minor page faults of the children the shell has waited for, which any
# process it started and reaped adds to. A command substitution is then run
# as a control and the change it makes is printed, so a zero for the section
# means something.
# shellcheck disable=SC2016
OS_RELEASE_NO_PROCESS_SCRIPT='
read -r -a _test_before < "/proc/$$/stat"
. "$1/00_shell-options.sh"
read -r -a _test_after < "/proc/$$/stat"
: "$(:)"
read -r -a _test_control < "/proc/$$/stat"
printf "%s\n" "${LINUX_DISTRIBUTION-unset}"
declare -p LINUX_DISTRIBUTION
printf "section=%s\n" "$((_test_after[10] - _test_before[10]))"
printf "control=%s\n" "$((_test_control[10] - _test_after[10]))"
'

@test "00_shell-options.sh exports the ID of this machine's os-release as LINUX_DISTRIBUTION without starting a process" {
    require_file os-release /etc/os-release
    require_file "/proc/<pid>/stat" "/proc/$$/stat"
    local _id
    # Worked out the way the section used to, as the reference.
    # shellcheck source=/dev/null
    _id="$(. /etc/os-release && echo "${ID}")"
    [ -n "${_id}" ]
    # An inherited value must not be kept in place of the file's.
    run_section_shell LINUX_DISTRIBUTION=inherited non-interactive "${OS_RELEASE_NO_PROCESS_SCRIPT}"
    [ "${status}" -eq 0 ]
    [ -z "${stderr}" ]
    [ "${lines[0]}" = "${_id}" ]
    [ "${lines[1]}" = "declare -x LINUX_DISTRIBUTION=\"${_id}\"" ]
    [ "${lines[2]}" = 'section=0' ]
    # The control did start a process, and the counter showed it.
    [[ "${lines[3]}" == control=* ]]
    [ "${lines[3]#control=}" -gt 0 ]
}

@test "00_shell-options.sh reads this machine's os-release when CREDFETO_TEST_ROOT is empty" {
    require_file os-release /etc/os-release
    local _id
    # shellcheck source=/dev/null
    _id="$(. /etc/os-release && echo "${ID}")"
    # shellcheck disable=SC2016
    run_section_shell CREDFETO_TEST_ROOT= non-interactive '. "$1/00_shell-options.sh"; printf "<%s>\n" "${LINUX_DISTRIBUTION-unset}"'
    [ "${status}" -eq 0 ]
    [ "${output}" = "<${_id}>" ]
}

# Writes the given content, with printf so a test controls the line endings,
# to the os-release under the stand-in root and prints that file's path.
# Usage: write_stand_in_os_release <printf-format>
write_stand_in_os_release() {
    local _os_release
    _os_release="$(stand_in_root)/etc/os-release"
    mkdir -p "${_os_release%/*}"
    # The format is the test's own literal.
    # shellcheck disable=SC2059
    printf "$1" > "${_os_release}"
    printf '%s\n' "${_os_release}"
}

# Sources 00_shell-options.sh reading an os-release with the given content
# from the stand-in root, and leaves "<LINUX_DISTRIBUTION>" in $output, in
# angle brackets so stray white space shows. Any VAR=value arguments are set
# in the shell's environment first.
# Usage: run_shell_options_with_os_release <printf-format> [<VAR=value> ...]
run_shell_options_with_os_release() {
    write_stand_in_os_release "$1" > /dev/null
    # shellcheck disable=SC2016
    run_section_shell CREDFETO_TEST_ROOT="$(stand_in_root)" "${@:2}" non-interactive '. "$1/00_shell-options.sh"; printf "<%s>\n" "${LINUX_DISTRIBUTION-unset}"'
}

@test "00_shell-options.sh takes the ID from among the other os-release lines, not a name that only contains ID" {
    run_shell_options_with_os_release 'NAME="Cachy OS"\nID_LIKE=arch\nID=cachyos\nBUILD_ID=rolling\nVERSION_ID="1"\n'
    [ "${status}" -eq 0 ]
    [ -z "${stderr}" ]
    [ "${output}" = '<cachyos>' ]
}

@test "00_shell-options.sh drops the quotes os-release allows round the ID" {
    run_shell_options_with_os_release 'ID="arch"\n'
    [ "${output}" = '<arch>' ]
    run_shell_options_with_os_release "ID='arch'\n"
    [ "${output}" = '<arch>' ]
}

@test "00_shell-options.sh reads an ID on a last line with no newline, and one with trailing white space or a carriage return" {
    run_shell_options_with_os_release 'NAME=x\nID=arch'
    [ "${output}" = '<arch>' ]
    run_shell_options_with_os_release 'ID=arch \t\nNAME=x\n'
    [ "${output}" = '<arch>' ]
    run_shell_options_with_os_release 'ID="arch"\r\nNAME=x\r\n'
    [ "${output}" = '<arch>' ]
}

@test "00_shell-options.sh takes the last ID when os-release has more than one, as sourcing the file would" {
    run_shell_options_with_os_release 'ID=debian\nID=arch\n'
    [ "${output}" = '<arch>' ]
}

@test "00_shell-options.sh leaves LINUX_DISTRIBUTION empty, not inherited, when os-release has no ID" {
    run_shell_options_with_os_release 'NAME=x\nVERSION_ID=1\n' LINUX_DISTRIBUTION=inherited
    [ "${status}" -eq 0 ]
    [ "${output}" = '<>' ]
}

@test "00_shell-options.sh leaves LINUX_DISTRIBUTION alone when there is no os-release" {
    # shellcheck disable=SC2016
    run_section_shell CREDFETO_TEST_ROOT="$(stand_in_root)" non-interactive '. "$1/00_shell-options.sh"; printf "<%s>\n" "${LINUX_DISTRIBUTION-unset}"'
    [ "${status}" -eq 0 ]
    [ -z "${stderr}" ]
    [ "${output}" = '<unset>' ]
}

@test "00_shell-options.sh sets nothing else from os-release and leaves no variable of its own behind" {
    write_stand_in_os_release 'NAME="Arch Linux"\nID=arch\nID_LIKE=other\nBUILD_ID=rolling\nLOGO=archlinux-logo\n' > /dev/null
    # Prints the names the section added to the shell.
    # shellcheck disable=SC2016
    run_section_shell CREDFETO_TEST_ROOT="$(stand_in_root)" non-interactive 'before="$(compgen -v)"; . "$1/00_shell-options.sh"; comm -13 <(printf "%s\n" "$before" before | sort) <(compgen -v | sort)'
    [ "${status}" -eq 0 ]
    grep -qx 'LINUX_DISTRIBUTION' <<< "${output}"
    run ! grep -xE 'NAME|ID|ID_LIKE|BUILD_ID|LOGO|_bashrc_d_.*' <<< "${output}"
}

@test "85_pacman.sh defines its aliases from the ID 00_shell-options.sh read, quoted or not, and not for another distribution" {
    # shellcheck disable=SC2016
    local _script='. "$1/00_shell-options.sh"; . "$1/85_pacman.sh"; alias pacman'
    local _root _line
    _root="$(stand_in_root)"
    for _line in 'ID=arch' 'ID="cachyos"'; do
        write_stand_in_os_release "${_line}\n" > /dev/null
        run_section_shell CREDFETO_TEST_ROOT="${_root}" non-interactive "${_script}"
        [ "${status}" -eq 0 ]
        [ "${output}" = "alias pacman='sudo pacman'" ]
    done
    write_stand_in_os_release 'ID=debian\nID_LIKE=arch\n' > /dev/null
    run_section_shell CREDFETO_TEST_ROOT="${_root}" non-interactive "${_script}"
    [ "${status}" -ne 0 ]
    [ -z "${output}" ]
}

@test "40_bash-completion.sh loads bash-completion only in an interactive shell" {
    local _root
    _root="$(stand_in_root)"
    mkdir -p "${_root}/usr/share/bash-completion"
    # bash-completion installs a default (-D) completion, as this stand-in
    # does; bash has none without it.
    cat > "${_root}/usr/share/bash-completion/bash_completion" << 'EOF'
_comp_complete_load() { :; }
complete -D -F _comp_complete_load
EOF
    # shellcheck disable=SC2016
    local _script='. "$1/40_bash-completion.sh"; complete -p -D'
    run_section_shell CREDFETO_TEST_ROOT="${_root}" interactive "${_script}"
    [ "${status}" -eq 0 ]
    [ "${output}" = 'complete -F _comp_complete_load -D' ]
    run_section_shell CREDFETO_TEST_ROOT="${_root}" non-interactive "${_script}"
    [ "${status}" -ne 0 ]
}

# Writes a stand-in bash-completion script at the given path under the
# stand-in root, which leaves the given label in bash_completion_loaded.
# Usage: write_fake_bash_completion <path-under-root> <label>
write_fake_bash_completion() {
    local _file
    _file="$(stand_in_root)$1"
    mkdir -p "${_file%/*}"
    printf 'bash_completion_loaded=%s\n' "$2" > "${_file}"
}

# Sources 40_bash-completion.sh, then prints which stand-in it loaded.
# shellcheck disable=SC2016
BASH_COMPLETION_SECTION_SCRIPT='. "$1/40_bash-completion.sh"; printf "loaded=%s\n" "${bash_completion_loaded-none}"'

@test "40_bash-completion.sh loads the bash-completion package's script, ahead of /etc/bash_completion, only in an interactive shell" {
    write_fake_bash_completion /usr/share/bash-completion/bash_completion package
    write_fake_bash_completion /etc/bash_completion etc
    run_section_shell CREDFETO_TEST_ROOT="$(stand_in_root)" interactive "${BASH_COMPLETION_SECTION_SCRIPT}"
    [ "${status}" -eq 0 ]
    [ "${output}" = 'loaded=package' ]
    run_section_shell CREDFETO_TEST_ROOT="$(stand_in_root)" non-interactive "${BASH_COMPLETION_SECTION_SCRIPT}"
    [ "${status}" -eq 0 ]
    [ "${output}" = 'loaded=none' ]
}

@test "40_bash-completion.sh falls back to /etc/bash_completion when the package's script is missing" {
    write_fake_bash_completion /etc/bash_completion etc
    run_section_shell CREDFETO_TEST_ROOT="$(stand_in_root)" interactive "${BASH_COMPLETION_SECTION_SCRIPT}"
    [ "${status}" -eq 0 ]
    [ "${output}" = 'loaded=etc' ]
}

@test "40_bash-completion.sh loads nothing and reports nothing when neither script exists" {
    run_section_shell CREDFETO_TEST_ROOT="$(stand_in_root)" interactive "${BASH_COMPLETION_SECTION_SCRIPT}"
    [ "${status}" -eq 0 ]
    [ "${output}" = 'loaded=none' ]
    [[ "${stderr}" != *bash_completion* ]]
}

@test "70_nvm.sh loads nvm's bash completion only in an interactive shell" {
    local _nvm_dir="${BATS_TEST_TMPDIR}/nvm"
    write_fake_nvm "${_nvm_dir}" own
    run_nvm_section NVM_DIR="${_nvm_dir}" interactive
    [ "${lines[2]}" = 'completion=own' ]
    run_nvm_section NVM_DIR="${_nvm_dir}" non-interactive
    [ "${lines[2]}" = 'completion=none' ]
}

@test "70_nvm.sh loads the nvm package's bash completion only in an interactive shell" {
    setup_fake_nvm_package > /dev/null
    run_nvm_section interactive
    [ "${lines[2]}" = 'completion=package' ]
    run_nvm_section non-interactive
    [ "${lines[2]}" = 'completion=none' ]
}

# Writes a stand-in nvm package whose nvm.sh defines the nvm command and whose
# bash_completion, like nvm's own, registers __nvm for nvm only when nvm is
# already a command. The completion is therefore registered only when the
# section loads nvm.sh ahead of it.
write_fake_nvm_package_with_completion() {
    local _package
    _package="$(setup_fake_nvm_package)"
    echo 'nvm() { :; }' > "${_package}/nvm.sh"
    cat > "${_package}/bash_completion" << 'EOF'
if ! command -v nvm &> /dev/null; then
    return
fi
__nvm() { :; }
complete -o default -F __nvm nvm
EOF
}

@test "70_nvm.sh registers the nvm package's completion for nvm only in an interactive shell" {
    write_fake_nvm_package_with_completion
    # shellcheck disable=SC2016
    local _script='. "$1/70_nvm.sh"; complete -p nvm'
    run_section_shell CREDFETO_TEST_ROOT="$(stand_in_root)" interactive "${_script}"
    [ "${status}" -eq 0 ]
    [ "${output}" = 'complete -o default -F __nvm nvm' ]
    run_section_shell CREDFETO_TEST_ROOT="$(stand_in_root)" non-interactive "${_script}"
    [ "${status}" -ne 0 ]
    [ -z "${output}" ]
}

@test "78_socket-cli.sh registers socket's completion only in an interactive shell" {
    local _completion_dir="${HOME}/.local/share/socket/completion"
    mkdir -p "${_completion_dir}"
    echo '_socket_completion() { :; }' > "${_completion_dir}/socket-completion.bash"
    # shellcheck disable=SC2016
    local _script='. "$1/78_socket-cli.sh"; complete -p socket'
    run_section_shell interactive "${_script}"
    [ "${status}" -eq 0 ]
    [ "${output}" = 'complete -F _socket_completion socket' ]
    run_section_shell non-interactive "${_script}"
    [ "${status}" -ne 0 ]
}

# Sources 77_autojump.sh, then prints the status it returned, the j
# completion when there is one, and "hook" when PROMPT_COMMAND calls autojump.
# shellcheck disable=SC2016
AUTOJUMP_SECTION_SCRIPT='
. "$1/77_autojump.sh"
printf "status=%s\n" "$?"
complete -p j 2> /dev/null
[[ "${PROMPT_COMMAND[*]}" == *autojump_add_to_database* ]] && echo hook
true'

@test "77_autojump.sh registers autojump's completion and prompt hook only in an interactive shell" {
    write_fake_autojump "$(stand_in_root)/usr/share/autojump"
    run_section_shell CREDFETO_TEST_ROOT="$(stand_in_root)" interactive "${AUTOJUMP_SECTION_SCRIPT}"
    [ "${status}" -eq 0 ]
    [ "${output}" = $'status=0\ncomplete -F _autojump j\nhook' ]
    run_section_shell CREDFETO_TEST_ROOT="$(stand_in_root)" non-interactive "${AUTOJUMP_SECTION_SCRIPT}"
    [ "${status}" -eq 0 ]
    [ "${output}" = 'status=0' ]
    [ -z "${stderr}" ]
}

@test "77_autojump.sh registers nothing and reports nothing when autojump is not installed" {
    run_section_shell CREDFETO_TEST_ROOT="$(stand_in_root)" interactive "${AUTOJUMP_SECTION_SCRIPT}"
    [ "${status}" -eq 0 ]
    [ "${output}" = 'status=0' ]
    [[ "${stderr}" != *autojump* ]]
    run_section_shell CREDFETO_TEST_ROOT="$(stand_in_root)" non-interactive "${AUTOJUMP_SECTION_SCRIPT}"
    [ "${status}" -eq 0 ]
    [ "${output}" = 'status=0' ]
    [ -z "${stderr}" ]
}

@test "14_cd-aliases.sh defines the .. to .......... and cd.. to cd.......... aliases and cleans up its variables" {
    local _expected="" _dots=".." _path=".."
    while [ "${#_dots}" -le 10 ]; do
        _expected+="alias ${_dots}='cd ${_path}'"$'\n'"alias cd${_dots}='cd ${_path}'"$'\n'
        _dots+="."
        _path="../${_path}"
    done
    # shellcheck disable=SC2016
    run_section_shell non-interactive '. "$1/14_cd-aliases.sh"; alias -p; declare -p _cd_up_path _cd_up_dots 2> /dev/null; true'
    [ "${status}" -eq 0 ]
    [ "$(sort <<< "${output}")" = "$(sort <<< "${_expected%$'\n'}")" ]
}

# ── nvm loaded once ──────────────────────────────────────────────────────────
# nvm.sh is large, and loading it switches to the default Node.js, so every
# shell must load exactly one copy of it: the package's when that is
# installed, and otherwise the one NVM_DIR holds.

# Sources 70_nvm.sh, then prints the status it returned, NVM_DIR, which
# completion was loaded and whether NVM_DIR is exported.
# shellcheck disable=SC2016
NVM_SECTION_SCRIPT='
. "$1/70_nvm.sh"
printf "status=%s\n" "$?"
printf "NVM_DIR=%s\n" "${NVM_DIR-unset}"
printf "completion=%s\n" "${nvm_completion_loaded-none}"
printf "exported=%s\n" "$(export -p | grep -c "^declare -x NVM_DIR=")"
'

# Runs NVM_SECTION_SCRIPT reading the nvm package, if a test made one, from
# the stand-in root.
# Usage: run_nvm_section [<VAR=value> ...] interactive|non-interactive
run_nvm_section() {
    run_section_shell CREDFETO_TEST_ROOT="$(stand_in_root)" "${@:1:$#-1}" "${@: -1}" "${NVM_SECTION_SCRIPT}"
}

@test "70_nvm.sh loads the package's nvm.sh once and sets up NVM_DIR silently on a home that has none" {
    local _package _nvm_dir="${HOME}/.config/nvm"
    _package="$(setup_fake_nvm_package)"
    run_nvm_section non-interactive
    [ "${status}" -eq 0 ]
    [ -z "${stderr}" ]
    [ "${output}" = "$(printf '%s\n' 'status=0' "NVM_DIR=${_nvm_dir}" 'completion=none' 'exported=1')" ]
    assert_nvm_loads package
    [ "$(readlink "${_nvm_dir}/nvm.sh")" = "${_package}/nvm.sh" ]
    [ "$(readlink "${_nvm_dir}/nvm-exec")" = "${_package}/nvm-exec" ]
}

@test "70_nvm.sh loads the package's nvm.sh once when NVM_DIR already links to it, and keeps the NVM_DIR it was given" {
    local _package _nvm_dir="${BATS_TEST_TMPDIR}/data/nvm"
    _package="$(setup_fake_nvm_package)"
    mkdir -p "${_nvm_dir}"
    ln -s "${_package}/nvm.sh" "${_nvm_dir}/nvm.sh"
    ln -s "${_package}/nvm-exec" "${_nvm_dir}/nvm-exec"
    run_nvm_section NVM_DIR="${_nvm_dir}" non-interactive
    [ "${status}" -eq 0 ]
    [ -z "${stderr}" ]
    [ "${lines[1]}" = "NVM_DIR=${_nvm_dir}" ]
    assert_nvm_loads package
    [ ! -e "${HOME}/.config/nvm" ]
}

@test "70_nvm.sh loads only the package's nvm.sh and completion when NVM_DIR holds copies of its own" {
    local _nvm_dir="${BATS_TEST_TMPDIR}/data/nvm"
    setup_fake_nvm_package > /dev/null
    write_fake_nvm "${_nvm_dir}" own
    run_nvm_section NVM_DIR="${_nvm_dir}" interactive
    [ "${lines[0]}" = 'status=0' ]
    [ "${lines[2]}" = 'completion=package' ]
    assert_nvm_loads package
}

@test "70_nvm.sh puts NVM_DIR in ~/.nvm when there is no XDG_CONFIG_HOME, and replaces an empty NVM_DIR" {
    setup_fake_nvm_package > /dev/null
    run_nvm_section XDG_CONFIG_HOME= non-interactive
    [ "${lines[1]}" = "NVM_DIR=${HOME}/.nvm" ]
    [ -L "${HOME}/.nvm/nvm.sh" ]
    run_nvm_section NVM_DIR= non-interactive
    [ "${lines[1]}" = "NVM_DIR=${HOME}/.config/nvm" ]
    [ "${lines[3]}" = 'exported=1' ]
}

@test "70_nvm.sh reports a link it cannot make in NVM_DIR on stderr, and still loads the package's nvm.sh once" {
    local _nvm_dir="${BATS_TEST_TMPDIR}/data/nvm"
    setup_fake_nvm_package > /dev/null
    # A regular file where NVM_DIR should be makes the links fail.
    mkdir -p "${_nvm_dir%/*}"
    : > "${_nvm_dir}"
    run_nvm_section NVM_DIR="${_nvm_dir}" non-interactive
    [ "${lines[0]}" = 'status=0' ]
    [[ "${stderr}" == *"${_nvm_dir}/nvm.sh"* ]]
    [[ "${stderr}" == *"${_nvm_dir}/nvm-exec"* ]]
    assert_nvm_loads package
}

@test "70_nvm.sh replaces dangling links in NVM_DIR once, silently, and loads the package's nvm.sh once per source" {
    local _package _nvm_dir="${BATS_TEST_TMPDIR}/data/nvm" _gone="${BATS_TEST_TMPDIR}/nvm-moved-away"
    _package="$(setup_fake_nvm_package)"
    # Links left by an nvm that lived somewhere that is no longer there.
    mkdir -p "${_nvm_dir}"
    ln -s "${_gone}/nvm.sh" "${_nvm_dir}/nvm.sh"
    ln -s "${_gone}/nvm-exec" "${_nvm_dir}/nvm-exec"
    [ ! -e "${_nvm_dir}/nvm.sh" ]
    [ ! -e "${_nvm_dir}/nvm-exec" ]
    run_nvm_section NVM_DIR="${_nvm_dir}" non-interactive
    [ "${lines[0]}" = 'status=0' ]
    [ -z "${stderr}" ]
    [ "$(readlink "${_nvm_dir}/nvm.sh")" = "${_package}/nvm.sh" ]
    [ "$(readlink "${_nvm_dir}/nvm-exec")" = "${_package}/nvm-exec" ]
    assert_nvm_loads package
    run_nvm_section NVM_DIR="${_nvm_dir}" non-interactive
    [ "${lines[0]}" = 'status=0' ]
    [ -z "${stderr}" ]
    [ "$(readlink "${_nvm_dir}/nvm.sh")" = "${_package}/nvm.sh" ]
    [ "$(readlink "${_nvm_dir}/nvm-exec")" = "${_package}/nvm-exec" ]
    assert_nvm_loads package package
    # Nothing was made where the old links pointed.
    [ ! -e "${_gone}" ]
}

@test "70_nvm.sh loads the nvm.sh NVM_DIR holds once when the package is not installed, and links nothing" {
    local _nvm_dir="${BATS_TEST_TMPDIR}/data/nvm"
    write_fake_nvm "${_nvm_dir}" own
    run_nvm_section NVM_DIR="${_nvm_dir}" non-interactive
    [ "${status}" -eq 0 ]
    [ -z "${stderr}" ]
    [ "${output}" = "$(printf '%s\n' 'status=0' "NVM_DIR=${_nvm_dir}" 'completion=none' 'exported=1')" ]
    assert_nvm_loads own
    [ ! -e "${_nvm_dir}/nvm-exec" ]
}

@test "70_nvm.sh loads nothing and creates nothing when neither the package nor NVM_DIR has an nvm.sh" {
    local _nvm_dir="${BATS_TEST_TMPDIR}/data/nvm"
    run_nvm_section non-interactive
    [ "${status}" -eq 0 ]
    [ -z "${stderr}" ]
    [ "${output}" = "$(printf '%s\n' 'status=0' 'NVM_DIR=unset' 'completion=none' 'exported=0')" ]
    [ ! -e "${HOME}/.config/nvm" ]
    [ ! -e "${HOME}/.nvm" ]
    # A completion script with no nvm.sh beside it has nothing to complete.
    mkdir -p "${_nvm_dir}"
    echo 'nvm_completion_loaded=own' > "${_nvm_dir}/bash_completion"
    run_nvm_section NVM_DIR="${_nvm_dir}" interactive
    [ "${lines[0]}" = 'status=0' ]
    [ "${lines[2]}" = 'completion=none' ]
    assert_nvm_loads
}

# ── PATH sections sourced more than once ────────────────────────────────────
# A nested interactive shell, or run-dev-update started from a terminal,
# sources these sections in a shell whose PATH already has their entries.

# Sources the section at the given path twice, after the PATH helpers it
# calls, starting from the given PATH, and leaves the resulting PATH in
# $output. Any VAR=value arguments are set in the shell's environment first.
# Usage: run_section_twice <section-path> <starting-path> [<VAR=value> ...]
run_section_twice() {
    # shellcheck disable=SC2016
    run_section_shell "${@:3}" non-interactive 'PATH="$3"; . "$1/45_path-helpers.sh"; . "$2"; . "$2"; printf "%s\n" "$PATH"' "$1" "$2"
}

# Calls the named helper from 45_path-helpers.sh with a directory, starting
# from the given PATH, and leaves the resulting PATH in $output.
# Usage: run_path_helper <helper> <starting-path> <dir>
run_path_helper() {
    # shellcheck disable=SC2016
    run_section_shell non-interactive 'PATH="$3"; . "$1/45_path-helpers.sh"; "$2" "$4"; printf "%s\n" "$PATH"' "$1" "$2" "$3"
}

@test "_bashrc_d_path_append adds a directory to the end of a PATH that does not hold it" {
    run_path_helper _bashrc_d_path_append /usr/bin:/bin /opt/tool/bin
    [ "${status}" -eq 0 ]
    [ "${output}" = '/usr/bin:/bin:/opt/tool/bin' ]
}

@test "_bashrc_d_path_append leaves PATH alone when it already holds the directory, wherever it is" {
    local _path
    for _path in /opt/tool/bin:/usr/bin:/bin /usr/bin:/opt/tool/bin:/bin /usr/bin:/bin:/opt/tool/bin /opt/tool/bin; do
        run_path_helper _bashrc_d_path_append "${_path}" /opt/tool/bin
        [ "${output}" = "${_path}" ]
    done
}

@test "_bashrc_d_path_append matches whole entries only" {
    # Neither entry is /opt/tool, though both contain it.
    run_path_helper _bashrc_d_path_append /opt/tool/bin:/usr/opt/tool /opt/tool
    [ "${output}" = '/opt/tool/bin:/usr/opt/tool:/opt/tool' ]
}

@test "_bashrc_d_path_append gives an empty PATH no empty entry" {
    # An empty entry means the current directory.
    run_path_helper _bashrc_d_path_append '' /opt/tool/bin
    [ "${output}" = '/opt/tool/bin' ]
}

@test "_bashrc_d_path_prepend puts a directory at the front of a PATH that does not hold it" {
    run_path_helper _bashrc_d_path_prepend /usr/bin:/bin /opt/tool/bin
    [ "${status}" -eq 0 ]
    [ "${output}" = '/opt/tool/bin:/usr/bin:/bin' ]
}

@test "_bashrc_d_path_prepend leaves the directory first, once, wherever PATH held it and however often" {
    local _path
    for _path in /opt/tool/bin:/usr/bin:/bin /usr/bin:/opt/tool/bin:/bin /usr/bin:/bin:/opt/tool/bin \
        /opt/tool/bin:/usr/bin:/opt/tool/bin:/opt/tool/bin:/bin:/opt/tool/bin; do
        run_path_helper _bashrc_d_path_prepend "${_path}" /opt/tool/bin
        [ "${output}" = '/opt/tool/bin:/usr/bin:/bin' ]
    done
}

@test "_bashrc_d_path_prepend matches whole entries only" {
    # Neither entry is /opt/tool, though both contain it.
    run_path_helper _bashrc_d_path_prepend /opt/tool/bin:/usr/opt/tool /opt/tool
    [ "${output}" = '/opt/tool:/opt/tool/bin:/usr/opt/tool' ]
}

@test "_bashrc_d_path_prepend gives a PATH with nothing else in it no empty entry" {
    # An empty entry means the current directory.
    local _path
    for _path in '' /opt/tool/bin /opt/tool/bin:/opt/tool/bin; do
        run_path_helper _bashrc_d_path_prepend "${_path}" /opt/tool/bin
        [ "${output}" = '/opt/tool/bin' ]
    done
}

@test "_bashrc_d_path_prepend leaves no variable of its own behind" {
    # shellcheck disable=SC2016
    run_section_shell non-interactive '. "$1/45_path-helpers.sh"; _bashrc_d_path_prepend /opt/tool/bin; echo "${_bashrc_d_path_rest-unset}"'
    [ "${output}" = unset ]
}

@test "45_path-helpers.sh works in a POSIX sh, which the sh sections that call it are written for" {
    require_file dash /usr/bin/dash
    mkdir -p "${HOME}/.bun/bin"
    # shellcheck disable=SC2016
    run /usr/bin/dash -c 'PATH="/usr/bin:$HOME/.bun/bin:/bin"; . "$1/45_path-helpers.sh"; . "$1/50_paths.sh"; . "$1/75_bun.sh"; . "$1/50_paths.sh"; . "$1/75_bun.sh"; printf "%s\n" "$PATH"' _ "${SECTIONS_DIR}"
    [ "${status}" -eq 0 ]
    [ "${output}" = "${HOME}/.bun/bin:/usr/bin:/bin:${HOME}/.local/bin:${HOME}/.cargo/bin" ]
}

@test "50_paths.sh adds each of its PATH entries once however often it is sourced" {
    local _toolbox="${HOME}/.local/share/JetBrains/Toolbox/scripts"
    mkdir -p "${_toolbox}"
    run_section_twice "${SECTIONS_DIR}/50_paths.sh" /usr/bin:/bin
    [ "${output}" = "/usr/bin:/bin:${_toolbox}:${HOME}/.local/bin:${HOME}/.cargo/bin" ]
}

@test "50_paths.sh leaves the JetBrains Toolbox scripts directory off PATH when it does not exist" {
    run_section_twice "${SECTIONS_DIR}/50_paths.sh" /usr/bin:/bin
    [ "${output}" = "/usr/bin:/bin:${HOME}/.local/bin:${HOME}/.cargo/bin" ]
}

@test "55_go.sh adds GOPATH/bin to PATH once however often it is sourced" {
    local _gopath="${BATS_TEST_TMPDIR}/gopath"
    setup_fake_bin go
    # run_section_twice starts the section from the PATH it is given, so the
    # fake go is only found when its directory is in that PATH.
    run_section_twice "${SECTIONS_DIR}/55_go.sh" "${FAKE_BIN_DIR}:/usr/bin:/bin" GOPATH="${_gopath}"
    [ "${status}" -eq 0 ]
    [ "${output}" = "${FAKE_BIN_DIR}:/usr/bin:/bin:${_gopath}/bin" ]
    refute_fake_called '^go'
}

# Sources 55_go.sh once, after the PATH helpers it calls, with a fake go that
# answers every call with the given GOPATH, and leaves the resulting PATH in
# $output. Any VAR=value arguments are set in the shell's environment first.
# Usage: run_go_section_with_fake_go <gopath-go-reports> [<VAR=value> ...]
run_go_section_with_fake_go() {
    setup_fake_bin go
    seed_fake_output go <<< "$1"
    # shellcheck disable=SC2016
    run_section_shell PATH="${FAKE_BIN_DIR}:/usr/bin:/bin" "${@:2}" non-interactive '. "$1/45_path-helpers.sh"; . "$1/55_go.sh"; printf "%s\n" "$PATH"'
}

@test "55_go.sh takes GOPATH from the environment without starting go" {
    local _gopath="${BATS_TEST_TMPDIR}/gopath"
    run_go_section_with_fake_go "${BATS_TEST_TMPDIR}/go-default" GOPATH="${_gopath}"
    [ "${status}" -eq 0 ]
    [ "${output}" = "${FAKE_BIN_DIR}:/usr/bin:/bin:${_gopath}/bin" ]
    refute_fake_called '^go'
}

@test "55_go.sh asks go for GOPATH, once, when the environment has none" {
    local _gopath="${BATS_TEST_TMPDIR}/go-default"
    run_go_section_with_fake_go "${_gopath}"
    [ "${status}" -eq 0 ]
    [ "${output}" = "${FAKE_BIN_DIR}:/usr/bin:/bin:${_gopath}/bin" ]
    [ "$(cat "${FAKE_BIN_LOG}")" = 'go env GOPATH' ]
}

@test "55_go.sh asks go for GOPATH when the environment's is empty" {
    local _gopath="${BATS_TEST_TMPDIR}/go-default"
    run_go_section_with_fake_go "${_gopath}" GOPATH=
    [ "${status}" -eq 0 ]
    [ "${output}" = "${FAKE_BIN_DIR}:/usr/bin:/bin:${_gopath}/bin" ]
    [ "$(cat "${FAKE_BIN_LOG}")" = 'go env GOPATH' ]
}

@test "55_go.sh adds only the bin directory of the first entry of a GOPATH list, where go install writes" {
    local _first="${BATS_TEST_TMPDIR}/gopath-first" _second="${BATS_TEST_TMPDIR}/gopath-second"
    run_go_section_with_fake_go "${BATS_TEST_TMPDIR}/go-default" GOPATH="${_first}:${_second}"
    [ "${status}" -eq 0 ]
    # Not the list with /bin on the end, which is the first entry itself and
    # the second one's bin directory.
    [ "${output}" = "${FAKE_BIN_DIR}:/usr/bin:/bin:${_first}/bin" ]
    refute_fake_called '^go'
}

@test "55_go.sh takes the first entry of a GOPATH list that go reports" {
    local _first="${BATS_TEST_TMPDIR}/go-default-first" _second="${BATS_TEST_TMPDIR}/go-default-second"
    run_go_section_with_fake_go "${_first}:${_second}"
    [ "${status}" -eq 0 ]
    [ "${output}" = "${FAKE_BIN_DIR}:/usr/bin:/bin:${_first}/bin" ]
    [ "$(cat "${FAKE_BIN_LOG}")" = 'go env GOPATH' ]
}

@test "55_go.sh leaves no variable of its own behind" {
    # Compared with the variables 45_path-helpers.sh alone leaves, in a shell
    # with no GOPATH, so anything 55_go.sh kept to hold go's answer shows up.
    setup_fake_bin go
    seed_fake_output go <<< "${BATS_TEST_TMPDIR}/go-default"
    # shellcheck disable=SC2016
    run_section_shell PATH="${FAKE_BIN_DIR}:/usr/bin:/bin" non-interactive '. "$1/45_path-helpers.sh"; before="$(compgen -v)"; . "$1/55_go.sh"; diff <(printf "%s\n" "$before" before | sort) <(compgen -v | sort)'
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
}

@test "75_bun.sh puts bun first on PATH once however often it is sourced" {
    mkdir -p "${HOME}/.bun/bin"
    run_section_twice "${SECTIONS_DIR}/75_bun.sh" /usr/bin:/bin
    [ "${output}" = "${HOME}/.bun/bin:/usr/bin:/bin" ]
}

@test "75_bun.sh moves bun to the front of a PATH that has it in the middle, leaving it there once" {
    mkdir -p "${HOME}/.bun/bin"
    run_section_twice "${SECTIONS_DIR}/75_bun.sh" "/usr/bin:${HOME}/.bun/bin:/bin"
    [ "${output}" = "${HOME}/.bun/bin:/usr/bin:/bin" ]
}

@test "75_bun.sh moves bun to the front of a PATH that has it at the end, leaving it there once" {
    mkdir -p "${HOME}/.bun/bin"
    run_section_twice "${SECTIONS_DIR}/75_bun.sh" "/usr/bin:/bin:${HOME}/.bun/bin"
    [ "${output}" = "${HOME}/.bun/bin:/usr/bin:/bin" ]
}

@test "75_bun.sh leaves PATH alone when there is no ~/.bun" {
    run_section_twice "${SECTIONS_DIR}/75_bun.sh" /usr/bin:/bin
    [ "${output}" = '/usr/bin:/bin' ]
}

# Sources every section of the bash.bashrc.d directory in $1 three times over
# in one shell, in filename order each time, and prints the PATH that leaves.
# The script's own names are prefixed so that no section can change them.
# shellcheck disable=SC2016
ALL_SECTIONS_THREE_TIMES_SCRIPT='
for _shell_environment_test_pass in 1 2 3; do
    for _shell_environment_test_section in "$1"/*.sh; do
        . "${_shell_environment_test_section}"
    done
done
printf "PATH=%s\n" "$PATH"
'

# Writes a stand-in nvm package whose nvm.sh, each time it is sourced, puts
# the bin directory of the version the default alias names on PATH the way
# nvm 0.40's nvm_change_path does: prepended when PATH has no nvm entry, or
# when a system bin directory comes before the one it has, and otherwise put
# in place of that entry.
write_fake_nvm_package_using_default_alias() {
    local _package
    _package="$(setup_fake_nvm_package)"
    cat > "${_package}/nvm.sh" << 'EOF'
_fake_nvm_version="$(cat "$NVM_DIR/alias/default" 2> /dev/null)"
_fake_nvm_bin="$NVM_DIR/versions/node/$_fake_nvm_version/bin"
if [ -n "$_fake_nvm_version" ] && [ -d "$_fake_nvm_bin" ]; then
    if [ -z "$PATH" ]; then
        PATH="$_fake_nvm_bin"
    elif ! printf '%s\n' "$PATH" | grep -q "$NVM_DIR/versions/[^/]*/[^/]*/bin"; then
        PATH="$_fake_nvm_bin:$PATH"
    elif printf '%s\n' "$PATH" | grep -Eq "(^|:)(/usr(/local)?)?/bin:.*$NVM_DIR/versions/[^/]*/[^/]*/bin"; then
        PATH="$_fake_nvm_bin:$PATH"
    else
        PATH="$(printf '%s\n' "$PATH" | sed -e "s#$NVM_DIR/versions/[^/]*/[^/]*/bin[^:]*#$_fake_nvm_bin#")"
    fi
    export PATH
fi
unset _fake_nvm_version _fake_nvm_bin
EOF
}

@test "the bash.bashrc.d sections, sourced three times in one shell with bun and an nvm default alias, leave no PATH entry twice" {
    # A stand-in for the nvm package that changes PATH the way nvm does.
    write_fake_nvm_package_using_default_alias
    local _nvm_dir="${BATS_TEST_TMPDIR}/data/nvm" _node_bin _path
    _node_bin="${_nvm_dir}/versions/node/v99.0.0/bin"
    mkdir -p "${HOME}/.bun/bin" "${_node_bin}" "${_nvm_dir}/alias"
    # An installed version, as far as nvm can tell, and the default alias
    # that makes nvm put it on PATH each time nvm.sh is sourced.
    printf '#!/bin/sh\necho v99.0.0\n' > "${_node_bin}/node"
    chmod +x "${_node_bin}/node"
    echo 'v99.0.0' > "${_nvm_dir}/alias/default"
    run_section_shell CREDFETO_TEST_ROOT="$(stand_in_root)" NVM_DIR="${_nvm_dir}" non-interactive "${ALL_SECTIONS_THREE_TIMES_SCRIPT}"
    [ "${status}" -eq 0 ]
    _path="$(sed -n 's/^PATH=//p' <<< "${output}")"
    [ -n "${_path}" ]
    printf '%s\n' "${_path}"
    [ -z "$(tr ':' '\n' <<< "${_path}" | sort | uniq -d)" ]
    [[ "${_path}" == "${HOME}/.bun/bin:"* ]]
    # nvm did act on the alias, so the check above covered its entry.
    [ "$(tr ':' '\n' <<< "${_path}" | grep -cxF "${_node_bin}")" -eq 1 ]
}
