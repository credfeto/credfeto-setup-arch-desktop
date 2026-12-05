#!/usr/bin/env bats
# Acceptance tests for test/run-affected.sh, which picks the bats files that
# cover a set of changed paths.

load test_helper

RUN_AFFECTED="${REPO_DIR}/test/run-affected.sh"

setup() {
    export HOME="${BATS_TEST_TMPDIR}/home"
    mkdir -p "${HOME}"
    export GIT_AUTHOR_NAME="Test" GIT_AUTHOR_EMAIL="test@example.com"
    export GIT_COMMITTER_NAME="Test" GIT_COMMITTER_EMAIL="test@example.com"
}

# Prints the bats files the given paths select, as --list prints them.
# Usage: list_for <path> [<path> ...]
list_for() {
    "${RUN_AFFECTED}" --list "$@"
}

# Prints every bats file in the repo, as --list prints the full suite.
every_suite() {
    local _suite
    for _suite in "${REPO_DIR}"/test/*.bats; do
        printf 'test/%s\n' "${_suite##*/}"
    done | sort
}

# Makes a scratch repo holding run-affected.sh, lib/common and a passing
# suite for each name given, with a script for each suite to cover, all
# committed on main. AFFECTED_REPO names it. The branch "base" marks the
# commit, and the work carries on on the branch "topic".
# Usage: setup_affected_repo <suite> [<suite> ...]
setup_affected_repo() {
    local _suite
    AFFECTED_REPO="${BATS_TEST_TMPDIR}/repo"
    mkdir -p "${AFFECTED_REPO}/lib" "${AFFECTED_REPO}/test" "${AFFECTED_REPO}/settings/scripts/db" "${AFFECTED_REPO}/settings/scripts/git"
    cp "${REPO_DIR}/lib/common" "${AFFECTED_REPO}/lib/common"
    cp "${RUN_AFFECTED}" "${AFFECTED_REPO}/test/run-affected.sh"
    for _suite in "$@"; do
        printf '#!/usr/bin/env bats\n@test "%s runs" {\n    true\n}\n' "${_suite}" > "${AFFECTED_REPO}/test/${_suite}.bats"
    done
    printf 'one\n' > "${AFFECTED_REPO}/settings/scripts/db/query"
    printf 'one\n' > "${AFFECTED_REPO}/settings/scripts/git/fetch"
    git init --quiet --initial-branch=main "${AFFECTED_REPO}"
    git -C "${AFFECTED_REPO}" add -A
    git -C "${AFFECTED_REPO}" commit --quiet -m "initial"
    git -C "${AFFECTED_REPO}" branch base
    git -C "${AFFECTED_REPO}" switch --quiet -c topic
}

@test "run-affected selects nothing for a documentation-only change" {
    run list_for README.md CHANGELOG.md ai/local/index.md .ai-instructions
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"No bats suite covers the changed paths; nothing to run"* ]]
    [[ "${output}" != *"test/"* ]]
}

@test "run-affected runs every suite for lib/common" {
    run list_for lib/common
    [ "${status}" -eq 0 ]
    [ "${output}" = "$(every_suite)" ]
}

@test "run-affected runs every suite for the shared test helper" {
    run list_for test/test_helper.bash
    [ "${status}" -eq 0 ]
    [ "${output}" = "$(every_suite)" ]
}

@test "run-affected runs every suite for the workflow that runs the suites" {
    run list_for .github/workflows/test-shell-scripts.yml
    [ "${status}" -eq 0 ]
    [ "${output}" = "$(every_suite)" ]
}

@test "run-affected runs every suite for a path its map does not know" {
    run list_for README.md somewhere/new-file
    [ "${status}" -eq 0 ]
    [ "${output}" = "$(every_suite)" ]
}

@test "run-affected runs a changed suite on its own" {
    run list_for test/pacman.bats
    [ "${status}" -eq 0 ]
    [ "${output}" = "test/pacman.bats" ]
}

@test "run-affected runs nothing for a suite that has been deleted" {
    run list_for test/deleted-suite.bats
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"nothing to run"* ]]
}

@test "run-affected runs every linux suite for the linux helper" {
    run list_for test/linux_helper.bash
    [ "${status}" -eq 0 ]
    [ "${output}" = "$(printf '%s\n' test/linux-dev-install.bats test/linux-dev-update-publish.bats test/linux-dev-update.bats test/linux.bats)" ]
}

@test "run-affected runs its own suite for a change to itself" {
    run list_for test/run-affected.sh
    [ "${status}" -eq 0 ]
    [ "${output}" = "test/run-affected.bats" ]
}

@test "run-affected maps each settings/scripts folder to its suite and the deploying suite" {
    run list_for settings/scripts/db/dbappsettings
    [ "${output}" = "$(printf '%s\n' test/db.bats test/dev-scripts.bats)" ]
    run list_for settings/scripts/development/x
    [ "${output}" = "$(printf '%s\n' test/dev-scripts.bats test/development.bats)" ]
    run list_for settings/scripts/git/fetch
    [ "${output}" = "$(printf '%s\n' test/dev-scripts.bats test/git.bats)" ]
    run list_for settings/scripts/general/install-latest-dotnet
    [ "${output}" = "$(printf '%s\n' test/dev-scripts.bats test/dotnet-environment.bats test/general-install-latest-dotnet.bats test/general.bats test/linux-dev-install.bats test/linux-dev-update.bats)" ]
    run list_for settings/scripts/linux/dev-update
    [ "${output}" = "$(printf '%s\n' test/dev-scripts.bats test/install-steps.bats test/linux-dev-install.bats test/linux-dev-update-publish.bats test/linux-dev-update.bats test/linux.bats test/units.bats)" ]
    run list_for settings/scripts/new-folder/x
    [ "${output}" = "test/dev-scripts.bats" ]
}

@test "run-affected maps the .NET environment files to the suites that use them" {
    run list_for settings/dotnet-env/dotnet
    [ "${output}" = "$(printf '%s\n' test/dev-scripts.bats test/dotnet-environment.bats test/general-install-latest-dotnet.bats test/install-steps.bats test/install.bats)" ]
    run list_for lib/dotnet-environment
    [ "${output}" = "$(printf '%s\n' test/dev-scripts.bats test/dotnet-environment.bats test/general-install-latest-dotnet.bats test/install-steps.bats test/install.bats)" ]
    run list_for install.d/dotnet-environment
    [ "${output}" = "$(printf '%s\n' test/dev-scripts.bats test/dotnet-environment.bats test/general-install-latest-dotnet.bats test/install-steps.bats test/install.bats)" ]
}

@test "run-affected maps the shell environment files to their suites" {
    run list_for settings/bash.bashrc.d/45_path-helpers.sh
    [ "${output}" = "$(printf '%s\n' test/shell-environment.bats test/test-helper.bats test/units.bats)" ]
    run list_for settings/shell-env/x
    [ "${output}" = "test/shell-environment.bats" ]
    run list_for settings/user-tmpfiles.d/claude.conf
    [ "${output}" = "test/shell-environment.bats" ]
    run list_for install.d/shell-environment
    [ "${output}" = "$(printf '%s\n' test/install-steps.bats test/install.bats test/shell-environment.bats)" ]
}

@test "run-affected maps the install script and its steps to the install suites" {
    run list_for install
    [ "${output}" = "$(printf '%s\n' test/install-steps.bats test/install.bats)" ]
    run list_for install.d/harden-ssh
    [ "${output}" = "$(printf '%s\n' test/install-steps.bats test/install.bats)" ]
    run list_for install.d/dev-scripts
    [ "${output}" = "$(printf '%s\n' test/dev-scripts.bats test/install-steps.bats test/install.bats)" ]
    run list_for install.d/git-environment
    [ "${output}" = "$(printf '%s\n' test/dev-scripts.bats test/install-steps.bats test/install.bats)" ]
    run list_for install.d/configure-pacman
    [ "${output}" = "$(printf '%s\n' test/install-steps.bats test/install.bats test/pacman.bats)" ]
    run list_for settings/sshd/x.conf
    [ "${output}" = "test/install-steps.bats" ]
}

@test "run-affected maps units, hooks and the report action to their suites" {
    run list_for units/dev-update/dev-update.service
    [ "${output}" = "$(printf '%s\n' test/install-steps.bats test/linux-dev-install.bats test/units.bats)" ]
    run list_for units/pacman-sync/pacman-sync.timer
    [ "${output}" = "$(printf '%s\n' test/install-steps.bats test/units.bats)" ]
    run list_for hooks/networkmanager/x
    [ "${output}" = "$(printf '%s\n' test/install-steps.bats test/network-manager-hooks.bats)" ]
    run list_for hooks/pacman/x.hook
    [ "${output}" = "test/install-steps.bats" ]
    run list_for .github/actions/report-bats-results/action.yml
    [ "${output}" = "test/report-bats-results.bats" ]
}

@test "run-affected lists each suite once, sorted, whatever order the paths come in" {
    run list_for settings/scripts/git/fetch settings/scripts/db/query test/git.bats
    [ "${status}" -eq 0 ]
    [ "${output}" = "$(printf '%s\n' test/db.bats test/dev-scripts.bats test/git.bats)" ]
}

@test "run-affected selects every suite in the repo for a change to its own file" {
    local _suite _name
    for _suite in "${REPO_DIR}"/test/*.bats; do
        _name="test/${_suite##*/}"
        run list_for "${_name}"
        [ "${output}" = "${_name}" ]
    done
}

@test "run-affected fails, naming the option, for an option it does not know" {
    run "${RUN_AFFECTED}" --bogus
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Unknown option: --bogus"* ]]
}

@test "run-affected fails when --base has no ref" {
    run "${RUN_AFFECTED}" --base
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"--base needs a ref"* ]]
}

@test "run-affected fails, naming the suite, when its map names a suite that does not exist" {
    setup_affected_repo db
    run "${AFFECTED_REPO}/test/run-affected.sh" --list settings/scripts/db/query
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"maps a path to test/dev-scripts.bats, which does not exist"* ]]
}

@test "run-affected selects the suites for paths committed on the branch" {
    setup_affected_repo db dev-scripts git
    printf 'two\n' > "${AFFECTED_REPO}/settings/scripts/db/query"
    git -C "${AFFECTED_REPO}" commit --quiet -am "change db"
    run "${AFFECTED_REPO}/test/run-affected.sh" --list --base base
    [ "${status}" -eq 0 ]
    [ "${output}" = "$(printf '%s\n' test/db.bats test/dev-scripts.bats)" ]
}

@test "run-affected selects the suites for staged and unstaged changes" {
    setup_affected_repo db dev-scripts git
    printf 'two\n' > "${AFFECTED_REPO}/settings/scripts/db/query"
    git -C "${AFFECTED_REPO}" add settings/scripts/db/query
    printf 'two\n' > "${AFFECTED_REPO}/settings/scripts/git/fetch"
    run "${AFFECTED_REPO}/test/run-affected.sh" --list --base base
    [ "${status}" -eq 0 ]
    [ "${output}" = "$(printf '%s\n' test/db.bats test/dev-scripts.bats test/git.bats)" ]
}

@test "run-affected selects the suites for untracked files" {
    setup_affected_repo db dev-scripts git
    printf 'new\n' > "${AFFECTED_REPO}/settings/scripts/git/new-script"
    run "${AFFECTED_REPO}/test/run-affected.sh" --list --base base
    [ "${status}" -eq 0 ]
    [ "${output}" = "$(printf '%s\n' test/dev-scripts.bats test/git.bats)" ]
}

@test "run-affected runs nothing when the branch has no changes" {
    setup_affected_repo db dev-scripts git
    run "${AFFECTED_REPO}/test/run-affected.sh" --list --base base
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"nothing to run"* ]]
}

@test "run-affected fails, naming the ref, when the base cannot be found" {
    setup_affected_repo db dev-scripts git
    run "${AFFECTED_REPO}/test/run-affected.sh" --list
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Cannot find the base ref origin/main"* ]]
}

@test "run-affected runs bats on the selected suites only" {
    setup_affected_repo db dev-scripts git
    printf 'two\n' > "${AFFECTED_REPO}/settings/scripts/git/fetch"
    cd "${BATS_TEST_TMPDIR}"
    # A clean environment, as from a terminal. This bats run puts its own
    # libexec copy of bats first on PATH and exports the variables and
    # functions that copy needs; sh drops the functions, so the inner run
    # must find the bats a terminal would, with none of them.
    local _path=":${PATH}:"
    _path="${_path//:${BATS_LIBEXEC}:/:}"
    _path="${_path#:}"
    run env -i PATH="${_path%:}" HOME="${HOME}" LC_ALL=C TMPDIR="${BATS_TEST_TMPDIR}" \
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null \
        "${AFFECTED_REPO}/test/run-affected.sh" --base base 3>&-
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"ok 1 dev-scripts runs"* ]]
    [[ "${output}" == *"ok 2 git runs"* ]]
    [[ "${output}" != *"db runs"* ]]
}
