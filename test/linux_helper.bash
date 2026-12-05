#!/usr/bin/env bash
# Shared setup, fakes and assertions for the bats suites covering
# settings/scripts/linux/: linux.bats, linux-dev-update.bats,
# linux-dev-update-publish.bats and linux-dev-install.bats. The dev-update and
# dev-install tests are spread over several files so that no one file takes
# long enough to hold up the rest of a parallel run.
# Load it after test_helper, whose SCRIPTS_DIR and fakes it uses.

# Consumed by the .bats files that `load linux_helper`, not by this file
# itself, so shellcheck's single-file analysis can't see the use.
# shellcheck disable=SC2034
LINUX_DIR="${SCRIPTS_DIR}/linux"

REFERENCE_REPOS=(
    credfeto-setup-arch-desktop
    credfeto-global-pre-commit
    cs-template
    credfeto-orchestrator
    claude
    credfeto-ai-skills
)

# The SSH clone URL each reference repo is expected to come from: claude is
# owned by dnyw4l3n13, every other reference repo by credfeto.
# Usage: expected_clone_url <repo>
expected_clone_url() {
    case "$1" in
        claude) printf '%s\n' "git@github.com:dnyw4l3n13/claude.git" ;;
        *) printf '%s\n' "git@github.com:credfeto/$1.git" ;;
    esac
}

DEV_UPDATE_STEPS=(
    credfeto-setup-arch-desktop/install.d/dev-scripts
    credfeto-global-pre-commit/install
    claude/install
    credfeto-ai-skills/install
    credfeto-orchestrator/install-claude-hooks
)

setup() {
    export HOME="${BATS_TEST_TMPDIR}/home"
    mkdir -p "${HOME}"
    # These tests run from inside Claude Code sessions too, where CLAUDECODE=1
    # is inherited and would make dev-update/dev-install refuse to run.
    unset CLAUDECODE
    # Keeps the units install and the dev-update lock inside the test tree
    # rather than the real user config and runtime directories.
    unset XDG_CONFIG_HOME
    export XDG_RUNTIME_DIR="${BATS_TEST_TMPDIR}/run"
    mkdir -p "${XDG_RUNTIME_DIR}"
    # A caller's DEV_REFERENCE_DIR would make dev-install refuse to run and
    # send every step elsewhere, and a caller's DEV_UPDATE_LOCKED=1, which
    # dev-update gives the run it starts under the lock, would make it skip
    # the lock. A test that wants either sets it on its own call. Sorted
    # alphabetically.
    unset DEV_REFERENCE_DIR DEV_UPDATE_LOCKED
}

# Runs the one test of this file with the given name in a bats of its own,
# started with the given VAR=value settings as a caller of the suite might
# have them, so a test can show setup keeps them out of that test.
# Usage: run_this_suites_test_with <test-name> [<VAR=value> ...]
run_this_suites_test_with() {
    local _name="$1"
    shift
    run env "$@" bats --filter "^${_name}\$" "${BATS_TEST_FILENAME}"
}

# Fakes systemctl so `is-active` succeeds only for the given unit (pass
# "none" for neither network manager), `--user start` exits with
# FAKE_EXIT_systemctl_start when that is set, and every other call exits with
# FAKE_EXIT_systemctl (default 0), plus
# nm-online and systemd-networkd-wait-online, whose exit codes come from
# FAKE_EXIT_nm_online and FAKE_EXIT_systemd_networkd_wait_online. Any extra
# arguments are further tools to fake via setup_fake_bin.
setup_fake_network() {
    local _active="$1"
    shift
    setup_fake_bin nm-online systemd-networkd-wait-online "$@"
    replace_fake systemctl <<EOF
#!/bin/sh
printf 'systemctl %s\n' "\$*" >> "\${FAKE_BIN_LOG}"
if [ "\$1" = "is-active" ]; then
    [ "\$3" = "${_active}" ]
    exit
fi
if [ "\$2" = "start" ] && [ -n "\${FAKE_EXIT_systemctl_start:-}" ]; then
    exit "\${FAKE_EXIT_systemctl_start}"
fi
exit "\${FAKE_EXIT_systemctl:-0}"
EOF
    export SYSTEMD_NETWORKD_WAIT_ONLINE="${FAKE_BIN_DIR}/systemd-networkd-wait-online"
}

# Creates an executable stub at <root>/<relpath> that logs "<relpath> <args>"
# (just "<relpath>" when there are no arguments) to the fake log and exits
# with the given code.
# Usage: make_logging_stub <root> <relpath> [<exit-code>]
make_logging_stub() {
    local _path="$1/$2"
    mkdir -p "${_path%/*}"
    write_fake_script "${_path}" "$2" <<EOF
#!/bin/sh
printf '%s\n' "$2\${*:+ \$*}" >> "\${FAKE_BIN_LOG}"
exit ${3:-0}
EOF
}

# Creates an executable stub at <root>/<relpath> that logs "<name> <args>"
# (just "<name>" when there are no arguments) to the fake log and exits with
# the value of the named variable (default 0).
# Also puts a decoy of the same name on PATH that logs "PATH <name>", so a
# test can prove the stub was run from <root> rather than looked up on PATH.
# Usage: make_decoyed_logging_stub <root> <relpath> <exit-variable>
make_decoyed_logging_stub() {
    local _path="$1/$2" _name="${2##*/}"
    mkdir -p "${_path%/*}"
    write_fake_script "${_path}" "$2" <<EOF
#!/bin/sh
printf '%s\n' "${_name}\${*:+ \$*}" >> "\${FAKE_BIN_LOG}"
exit "\${$3:-0}"
EOF
    replace_fake "${_name}" <<EOF
#!/bin/sh
printf 'PATH %s\n' "${_name}" >> "\${FAKE_BIN_LOG}"
EOF
}

# Replaces the stub at <clone>/<relpath> with the real dotnet tool script and
# the lib it sources, and fakes dotnet to log each call with the folder it ran
# from, so a test can see which folder the tool script ends up acting from.
# dotnet new tool-manifest creates the manifest install-dotnet-tools checks for.
# Usage: use_real_dotnet_tool_script <clone> <relpath>
use_real_dotnet_tool_script() {
    mkdir -p "$1/$(dirname "$2")"
    cp "${REPO_DIR}/$2" "$1/$2"
    [ -d "$1/lib" ] || cp -R "${REPO_DIR}/lib" "$1/lib"
    replace_fake dotnet <<'EOF'
#!/bin/sh
printf 'dotnet %s PWD=%s\n' "$*" "${PWD}" >> "${FAKE_BIN_LOG}"
if [ "$1 $2" = "new tool-manifest" ]; then
    : > dotnet-tools.json
fi
exit 0
EOF
}

# Lines of the fake log in order, minus the network and session probes.
logged_steps() {
    grep -vE '^(systemctl is-active|nm-online|systemd-networkd-wait-online|id) |^systemctl --user show-environment$' "${FAKE_BIN_LOG}"
}

# Fakes git, logging every call. Any call exits with FAKE_EXIT_git when that
# is set and non-zero. Otherwise:
# - `git clone <url> <dest>` copies <dest>'s basename from FAKE_CLONE_SOURCE
#   when present, or else creates an empty directory;
# - `git -C <path> status --porcelain` reports a modified file when <path>'s
#   basename is FAKE_GIT_DIRTY, and a clean tree otherwise;
# - `git -C <path> switch` and `git -C <path> pull` exit with
#   FAKE_EXIT_git_switch and FAKE_EXIT_git_pull (default 0);
# - `git -C <path> rev-parse --show-toplevel` prints <path> resolved, so
#   every existing directory reads as a clone, or its parent when <path>'s
#   basename is FAKE_GIT_NOT_TOPLEVEL, as for a plain directory inside an
#   enclosing repo;
# - `git -C <path> rev-parse HEAD^{tree}` exits with
#   FAKE_EXIT_git_rev_parse_tree when that is set and non-zero, and
#   otherwise prints as every clone's tree the contents of FAKE_GIT_TREE_FILE
#   when that is set, so a test can move HEAD during a run, or else
#   FAKE_GIT_TREE (default tree-0);
# - `git -C <path> archive --format=tar -o <file> <tree-ish>` exits with
#   FAKE_EXIT_git_archive when that is set and non-zero, and otherwise
#   writes a tar of everything in <path> to <file>.
setup_fake_git() {
    FAKE_CLONE_SOURCE="${BATS_TEST_TMPDIR}/clone-source"
    mkdir -p "${FAKE_CLONE_SOURCE}"
    replace_fake git <<EOF
#!/bin/sh
# Read before the call is logged, so a test that moves HEAD once it sees
# the call in the log cannot change the tree this call prints.
_tree="\${FAKE_GIT_TREE:-tree-0}"
if [ -n "\${FAKE_GIT_TREE_FILE:-}" ]; then
    _tree="\$(cat "\${FAKE_GIT_TREE_FILE}")"
fi
printf 'git %s\n' "\$*" >> "\${FAKE_BIN_LOG}"
[ "\${FAKE_EXIT_git:-0}" -eq 0 ] || exit "\${FAKE_EXIT_git}"
if [ "\$1" = "clone" ]; then
    if [ -d ${FAKE_CLONE_SOURCE@Q}/"\$(basename "\$3")" ]; then
        cp -R ${FAKE_CLONE_SOURCE@Q}/"\$(basename "\$3")" "\$3"
    else
        mkdir -p "\$3"
    fi
    exit 0
fi
if [ "\$1" = "-C" ]; then
    case "\$3" in
        status)
            if [ "\$(basename "\$2")" = "\${FAKE_GIT_DIRTY:-}" ]; then
                printf ' M README.md\n'
            fi
            ;;
        switch) exit "\${FAKE_EXIT_git_switch:-0}" ;;
        pull) exit "\${FAKE_EXIT_git_pull:-0}" ;;
        archive)
            [ "\${FAKE_EXIT_git_archive:-0}" -eq 0 ] || exit "\${FAKE_EXIT_git_archive}"
            tar -C "\$2" -cf "\$6" .
            ;;
        rev-parse)
            if [ "\$4" = "HEAD^{tree}" ]; then
                [ "\${FAKE_EXIT_git_rev_parse_tree:-0}" -eq 0 ] || exit "\${FAKE_EXIT_git_rev_parse_tree}"
                printf '%s\n' "\${_tree}"
            elif [ "\$(basename "\$2")" = "\${FAKE_GIT_NOT_TOPLEVEL:-}" ]; then
                dirname "\$(readlink -f "\$2")"
            else
                readlink -f "\$2"
            fi
            ;;
    esac
fi
exit 0
EOF
}

# Prints the fake log lines expected when a reference clone is brought up
# to date: a clean status check, a switch to main and a fast-forward pull.
# Usage: expected_reference_update <repo>
expected_reference_update() {
    local _path="${HOME}/work/reference/$1"
    printf '%s\n' \
        "git -C ${_path} status --porcelain" \
        "git -C ${_path} switch main" \
        "git -C ${_path} pull --ff-only"
}

# Asserts the run never forced, reset or stashed a reference clone.
refute_destructive_git() {
    refute_fake_called '^git .*( reset| stash| --force| -f( |$)| -C [^ ]+ clean)'
}

# Prints, with mask_publish_names applied, the fake log lines expected when a
# reference repo is published and one of its installers is run from the
# snapshot: the read of HEAD's tree, the archive of HEAD, the chown to root
# and the installer itself.
# Usage: expected_published_step <repo> <installer>
expected_published_step() {
    printf '%s\n' \
        "git -C ${HOME}/work/reference/$1 rev-parse HEAD^{tree}" \
        "git -C ${HOME}/work/reference/$1 archive --format=tar -o ARCHIVE tree-0" \
        "sudo chown -R root:root ${DEV_PUBLISH_DIR}/$1-SNAPSHOT" \
        "$1/$2 --system"
}

# Replaces the temporary archive path and the snapshot timestamps in the
# lines read from stdin, which differ from run to run.
mask_publish_names() {
    sed -E -e 's/ -o [^ ]+ ([^ ]+)$/ -o ARCHIVE \1/' -e 's/-[0-9]{8}T[0-9]{6}\.[0-9]+Z$/-SNAPSHOT/'
}

# Lists the snapshot directories published for the given repo, oldest first.
# Usage: published_snapshots <repo>
published_snapshots() {
    find "${DEV_PUBLISH_DIR}" -mindepth 1 -maxdepth 1 -type d -name "$1-*Z" -printf '%f\n' | sort
}

# Online under NetworkManager (or the given active unit, as for
# setup_fake_network), every reference clone present, every install step a
# logging stub; git and the reference clone's update-dotnet-tools are faked
# so nothing reaches a real remote or the real dotnet tool restore.
# Snapshots are published into a writable directory in the test tree, so only
# the chown to root goes through the fake sudo, which logs it without running
# it.
# Usage: setup_dev_update_fixture [<active-unit>]
setup_dev_update_fixture() {
    setup_fake_network "${1:-NetworkManager.service}"
    setup_fake_sudo
    setup_fake_git
    export DEV_PUBLISH_DIR="${BATS_TEST_TMPDIR}/published"
    local _step
    mkdir -p "${REFERENCE_REPOS[@]/#/${HOME}/work/reference/}"
    for _step in "${DEV_UPDATE_STEPS[@]}"; do
        make_logging_stub "${HOME}/work/reference" "${_step}"
    done
    make_decoyed_logging_stub "${HOME}/work/reference" \
        credfeto-setup-arch-desktop/settings/scripts/general/update-dotnet-tools \
        FAKE_EXIT_update_dotnet_tools
}

# The lock publish_reference_repo takes in DEV_PUBLISH_DIR.
publish_lock_file() {
    printf '%s/.publish.lock' "${DEV_PUBLISH_DIR}"
}

# Asserts the run removed, through sudo, the snapshot of the given repo it
# made but never switched to; the fake sudo logs it without running it.
# Usage: assert_unswitched_snapshot_removed <repo>
assert_unswitched_snapshot_removed() {
    assert_fake_called "^sudo rm -rf ${DEV_PUBLISH_DIR}/$1-[0-9]{8}T[0-9]{6}\\.[0-9]+Z\$"
}

# Asserts the run died before publishing or installing anything.
refute_any_publish() {
    [ -z "$(published_snapshots credfeto-global-pre-commit)" ]
    refute_switch_or_install
}

# Asserts the run switched no link and installed nothing, for a run that died
# after making its snapshot: the fake sudo only logs the snapshot's removal,
# so the snapshot itself stays behind.
refute_switch_or_install() {
    [ ! -e "${DEV_PUBLISH_DIR}/credfeto-global-pre-commit" ]
    refute_fake_called '^credfeto-global-pre-commit/install'
    refute_fake_called '^systemctl --user start '
}
