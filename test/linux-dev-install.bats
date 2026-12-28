#!/usr/bin/env bats
# Acceptance tests for settings/scripts/linux/dev-install.

load test_helper
load linux_helper

# Online under NetworkManager with dotnet present. The cloned
# credfeto-setup-arch-desktop carries the real units/dev-update and
# lib/common, so its units install runs for real against the fake
# systemctl, plus logging stubs in place of dev-update and
# install-dotnet-tools. Pass another active unit (as for setup_fake_network)
# to change the network manager.
# id reports a normal user, and the fake systemctl answers the session probe,
# so the preflight passes whoever runs the tests.
# Usage: setup_dev_install_fixture [<active-unit>]
setup_dev_install_fixture() {
    setup_fake_network "${1:-NetworkManager.service}" dotnet id
    seed_fake_output id <<< "1000"
    setup_fake_git

    local _clone="${FAKE_CLONE_SOURCE}/credfeto-setup-arch-desktop"
    mkdir -p "${_clone}/units"
    cp -R "${REPO_DIR}/lib" "${_clone}/lib"
    cp -R "${REPO_DIR}/units/dev-update" "${_clone}/units/dev-update"
    make_logging_stub "${_clone}" settings/scripts/linux/dev-update
    make_decoyed_logging_stub "${_clone}" settings/scripts/general/install-dotnet-tools \
        FAKE_EXIT_install_dotnet_tools
}

@test "dev-install dies inside a Claude Code session" {
    setup_dev_install_fixture
    run env CLAUDECODE=1 "${LINUX_DIR}/dev-install"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"must not be run from a Claude Code session"* ]]
    [ ! -s "${FAKE_BIN_LOG}" ]
    [ ! -e "${HOME}/work/reference" ]
}

@test "dev-install dies as root, saying to run it as the normal user, before cloning anything" {
    setup_dev_install_fixture
    seed_fake_output id <<< "0"
    run "${LINUX_DIR}/dev-install"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"dev-install must not be run as root; run it as your normal user, as it calls sudo itself"* ]]
    [ -z "$(logged_steps)" ]
    [ ! -e "${HOME}/work/reference" ]
}

@test "dev-install dies when the systemd user manager cannot be reached, saying to run it from a logged-in session, before cloning anything" {
    setup_dev_install_fixture
    run env FAKE_EXIT_systemctl=1 "${LINUX_DIR}/dev-install"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Cannot reach your systemd user manager; run dev-install from a logged-in session"* ]]
    assert_fake_called '^systemctl --user show-environment$'
    [ -z "$(logged_steps)" ]
    [ ! -e "${HOME}/work/reference" ]
}

@test "dev-install dies at once when offline, before cloning anything" {
    setup_dev_install_fixture
    run env FAKE_EXIT_nm_online=1 "${LINUX_DIR}/dev-install"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"No network connection"* ]]
    [ -z "$(logged_steps)" ]
    [ ! -e "${HOME}/work/reference" ]
}

@test "dev-install dies when neither network manager is active, before cloning anything" {
    setup_dev_install_fixture none
    run "${LINUX_DIR}/dev-install"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"No supported network manager (NetworkManager or systemd-networkd) is running"* ]]
    [[ "${output}" != *"No network connection"* ]]
    [ -z "$(logged_steps)" ]
    [ ! -e "${HOME}/work/reference" ]
}

@test "dev-install dies when dotnet is not on PATH" {
    setup_dev_install_fixture
    rm "${FAKE_BIN_DIR}/dotnet"
    # The real dotnet lives in /usr/bin, so PATH is cut down to the fakes
    # plus only the tools the scripts need before the dotnet check.
    local _minbin="${BATS_TEST_TMPDIR}/minbin"
    mkdir -p "${_minbin}"
    ln -s "$(command -v dirname)" "${_minbin}/dirname"
    ln -s "$(command -v readlink)" "${_minbin}/readlink"

    run env PATH="${FAKE_BIN_DIR}:${_minbin}" "${LINUX_DIR}/dev-install"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"dotnet is not on PATH"* ]]
    [ -z "$(logged_steps)" ]
    [ ! -e "${HOME}/work/reference" ]
}

@test "dev-install creates the reference tree, clones every repo over SSH, then installs" {
    setup_dev_install_fixture
    cd "${BATS_TEST_TMPDIR}"

    run "${LINUX_DIR}/dev-install"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Dev environment installed"* ]]
    [ -d "${HOME}/work/reference" ]

    local _repo
    for _repo in "${REFERENCE_REPOS[@]}"; do
        grep -qxF "git clone $(expected_clone_url "${_repo}") ${HOME}/work/reference/${_repo}" "${FAKE_BIN_LOG}"
    done
    refute_fake_called 'https://'
}

@test "the dev-install tests pass when whoever runs the suite has DEV_REFERENCE_DIR set" {
    run_this_suites_test_with "dev-install creates the reference tree, clones every repo over SSH, then installs" DEV_REFERENCE_DIR="${BATS_TEST_TMPDIR}/callers-reference"
    [ "${status}" -eq 0 ]
    [ "${lines[0]}" = "1..1" ]
    [[ "${lines[1]}" == "ok 1 "* ]]
}

@test "dev-install clones claude from dnyw4l3n13 and the other reference repos from credfeto, into owner-free paths" {
    setup_dev_install_fixture
    cd "${BATS_TEST_TMPDIR}"

    run "${LINUX_DIR}/dev-install"
    [ "${status}" -eq 0 ]

    local _ref="${HOME}/work/reference"
    grep -qxF "git clone git@github.com:dnyw4l3n13/claude.git ${_ref}/claude" "${FAKE_BIN_LOG}"
    refute_fake_called '^git clone git@github\.com:credfeto/claude\.git'
    [ "$(grep -c '^git clone git@github\.com:credfeto/' "${FAKE_BIN_LOG}")" -eq "$((${#REFERENCE_REPOS[@]} - 1))" ]
    [ "$(grep -c '^git clone git@github\.com:dnyw4l3n13/' "${FAKE_BIN_LOG}")" -eq 1 ]
    refute_fake_called 'https://'
}

@test "dev-install clones each reference repo, switches it to main and fast-forwards it, then installs in order" {
    setup_dev_install_fixture
    cd "${BATS_TEST_TMPDIR}"

    run "${LINUX_DIR}/dev-install"
    [ "${status}" -eq 0 ]

    local _repo
    expected="$(
        for _repo in "${REFERENCE_REPOS[@]}"; do
            printf '%s\n' "git clone $(expected_clone_url "${_repo}") ${HOME}/work/reference/${_repo}"
            expected_reference_update "${_repo}"
        done
        printf '%s\n' \
            "install-dotnet-tools" \
            "systemctl --user daemon-reload" \
            "systemctl --user enable dev-update.timer" \
            "settings/scripts/linux/dev-update --fail-if-running"
    )"
    [ "$(logged_steps)" = "${expected}" ]
    refute_destructive_git
}

@test "dev-install switches an already-present reference clone to main and fast-forwards it before running the units installer" {
    setup_dev_install_fixture
    mkdir -p "${HOME}/work/reference"
    cp -R "${FAKE_CLONE_SOURCE}/credfeto-setup-arch-desktop" "${HOME}/work/reference/credfeto-setup-arch-desktop"

    run "${LINUX_DIR}/dev-install"
    [ "${status}" -eq 0 ]

    local _path="${HOME}/work/reference/credfeto-setup-arch-desktop"
    refute_fake_called '^git clone .*/credfeto-setup-arch-desktop\.git'
    [ "$(grep -A 2 -xF "git -C ${_path} status --porcelain" "${FAKE_BIN_LOG}")" = "$(expected_reference_update credfeto-setup-arch-desktop)" ]
    [ "$(grep -n -m 1 -xF "git -C ${_path} pull --ff-only" "${FAKE_BIN_LOG}" | cut -d: -f1)" \
        -lt "$(grep -n -m 1 -xF "systemctl --user daemon-reload" "${FAKE_BIN_LOG}" | cut -d: -f1)" ]
    refute_destructive_git
}

@test "dev-install dies on a reference clone that is dirty, cannot be switched to main or cannot be fast-forwarded, and runs nothing after" {
    local _path _case _override _message _last
    for _case in dirty switch pull; do
        setup_dev_install_fixture
        mkdir -p "${HOME}/work/reference/claude"
        _path="${HOME}/work/reference/claude"
        case "${_case}" in
            dirty)
                _override="FAKE_GIT_DIRTY=claude"
                _message="Uncommitted changes in ${_path}"
                _last="git -C ${_path} status --porcelain"
                ;;
            switch)
                _override="FAKE_EXIT_git_switch=1"
                _message="Failed to switch ${HOME}/work/reference/credfeto-setup-arch-desktop to main"
                _last="git -C ${HOME}/work/reference/credfeto-setup-arch-desktop switch main"
                ;;
            pull)
                _override="FAKE_EXIT_git_pull=1"
                _message="Failed to fast-forward ${HOME}/work/reference/credfeto-setup-arch-desktop"
                _last="git -C ${HOME}/work/reference/credfeto-setup-arch-desktop pull --ff-only"
                ;;
        esac

        run env "${_override}" "${LINUX_DIR}/dev-install"
        [ "${status}" -eq 1 ]
        [[ "${output}" == *"${_message}"* ]]
        [ "$(tail -n 1 "${FAKE_BIN_LOG}")" = "${_last}" ]
        refute_destructive_git

        rm -rf "${HOME}/work/reference" "${FAKE_CLONE_SOURCE}"
    done
}

@test "dev-install clones only the reference repos that are missing" {
    setup_dev_install_fixture
    mkdir -p "${HOME}/work/reference/cs-template" "${HOME}/work/reference/claude"

    run "${LINUX_DIR}/dev-install"
    [ "${status}" -eq 0 ]
    refute_fake_called '^git clone .*/cs-template\.git'
    refute_fake_called '^git clone .*/claude\.git'
    assert_fake_called '^git clone git@github\.com:credfeto/credfeto-ai-skills\.git '
    [ "$(grep -c '^git clone ' "${FAKE_BIN_LOG}")" -eq "$((${#REFERENCE_REPOS[@]} - 2))" ]
}

@test "dev-install dies if a clone fails" {
    setup_dev_install_fixture
    run env FAKE_EXIT_git=128 "${LINUX_DIR}/dev-install"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to clone credfeto-setup-arch-desktop"* ]]
    refute_fake_called '^install-dotnet-tools'
}

@test "dev-install runs the reference clone's install-dotnet-tools, not the one on PATH, which acts from \$HOME" {
    setup_dev_install_fixture
    use_real_dotnet_tool_script "${FAKE_CLONE_SOURCE}/credfeto-setup-arch-desktop" \
        settings/scripts/general/install-dotnet-tools
    cd "${BATS_TEST_TMPDIR}"
    run "${LINUX_DIR}/dev-install"
    [ "${status}" -eq 0 ]
    assert_fake_called "^dotnet tool install --local --allow-roll-forward sleet PWD=${HOME}\$"
    refute_fake_called "^dotnet .* PWD=${BATS_TEST_TMPDIR}\$"
    [[ "${output}" == *"Running ${HOME}/work/reference/credfeto-setup-arch-desktop/settings/scripts/general/install-dotnet-tools..."* ]]
    refute_fake_called '^PATH '
}

@test "dev-install dies if install-dotnet-tools fails" {
    setup_dev_install_fixture
    run env FAKE_EXIT_install_dotnet_tools=1 "${LINUX_DIR}/dev-install"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to install dotnet tools"* ]]
    refute_fake_called '^systemctl --user (daemon-reload|enable)'
}

@test "dev-install symlinks the units from the reference clone and enables the timer" {
    setup_dev_install_fixture
    run "${LINUX_DIR}/dev-install"
    [ "${status}" -eq 0 ]

    assert_dev_update_units_linked_to "${HOME}/work/reference/credfeto-setup-arch-desktop/units/dev-update"
    assert_fake_called '^systemctl --user daemon-reload$'
    assert_fake_called '^systemctl --user enable dev-update\.timer$'
}

@test "dev-install runs the reference clone's dev-update as its last step and leaves starting the timer to it" {
    setup_dev_install_fixture
    run "${LINUX_DIR}/dev-install"
    [ "${status}" -eq 0 ]
    [ "$(tail -n 1 "${FAKE_BIN_LOG}")" = "settings/scripts/linux/dev-update --fail-if-running" ]
    refute_fake_called '^systemctl --user start '
}

@test "dev-install dies, saying to re-run it, when another dev-update holds the lock" {
    setup_dev_install_fixture
    # The clone's real dev-update, so the held lock is met as in a real run.
    cp "${LINUX_DIR}/dev-update" "${FAKE_CLONE_SOURCE}/credfeto-setup-arch-desktop/settings/scripts/linux/dev-update"
    exec 8>"${XDG_RUNTIME_DIR}/dev-update.lock"
    flock -n 8

    run "${LINUX_DIR}/dev-install"

    exec 8>&-
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Another dev-update is running; re-run dev-install when it finishes"* ]]
    [[ "${output}" != *"dev-update is already running"* ]]
    [[ "${output}" != *"Dev environment installed"* ]]
    refute_fake_called '^systemctl --user start '
}

@test "dev-install dies before doing anything when DEV_REFERENCE_DIR is not the default, naming the default" {
    setup_dev_install_fixture
    local _ref="${BATS_TEST_TMPDIR}/elsewhere"
    run env DEV_REFERENCE_DIR="${_ref}" "${LINUX_DIR}/dev-install"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"DEV_REFERENCE_DIR is set to ${_ref}, but only the default ${HOME}/work/reference is supported"* ]]
    [ ! -s "${FAKE_BIN_LOG}" ]
    [ ! -e "${_ref}" ]
    [ ! -e "${HOME}/work/reference" ]
}

@test "dev-install accepts DEV_REFERENCE_DIR set to the default" {
    setup_dev_install_fixture
    run env DEV_REFERENCE_DIR="${HOME}/work/reference" "${LINUX_DIR}/dev-install"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Dev environment installed"* ]]
}

@test "dev-install dies if dev-update fails" {
    setup_dev_install_fixture
    make_logging_stub "${FAKE_CLONE_SOURCE}/credfeto-setup-arch-desktop" settings/scripts/linux/dev-update 1
    run "${LINUX_DIR}/dev-install"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to run"*"settings/scripts/linux/dev-update"* ]]
    refute_fake_called '^systemctl --user start '
}
