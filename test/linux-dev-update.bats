#!/usr/bin/env bats
# Acceptance tests for settings/scripts/linux/dev-update: its arguments, its
# lock, and bringing the reference clones up to date. Publishing the clones
# and running their installers is covered by linux-dev-update-publish.bats.

load test_helper
load linux_helper

@test "dev-update dies inside a Claude Code session" {
    setup_dev_update_fixture
    run env CLAUDECODE=1 "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"must not be run from a Claude Code session"* ]]
    [ ! -s "${FAKE_BIN_LOG}" ]
}

@test "dev-update dies at once when offline" {
    setup_dev_update_fixture
    run env FAKE_EXIT_nm_online=1 "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"No network connection"* ]]
    [ -z "$(logged_steps)" ]
}

@test "dev-update dies when neither network manager is active" {
    setup_dev_update_fixture none
    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Neither NetworkManager nor systemd-networkd is active"* ]]
    [[ "${output}" == *"No supported network manager (NetworkManager or systemd-networkd) is running"* ]]
    [[ "${output}" != *"No network connection"* ]]
    [ -z "$(logged_steps)" ]
}

@test "dev-update exits 0 without doing anything while another run holds the lock" {
    setup_dev_update_fixture
    exec 8>"${XDG_RUNTIME_DIR}/dev-update.lock"
    flock -n 8

    run "${LINUX_DIR}/dev-update"

    exec 8>&-
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"dev-update is already running"* ]]
    [ ! -s "${FAKE_BIN_LOG}" ]
}

@test "dev-update --fail-if-running dies without doing anything while another run holds the lock" {
    setup_dev_update_fixture
    exec 8>"${XDG_RUNTIME_DIR}/dev-update.lock"
    flock -n 8

    run "${LINUX_DIR}/dev-update" --fail-if-running

    exec 8>&-
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Another dev-update is running; re-run dev-install when it finishes"* ]]
    [[ "${output}" != *"dev-update is already running"* ]]
    [ ! -s "${FAKE_BIN_LOG}" ]
}

@test "dev-update --fail-if-running runs normally when the lock is free" {
    setup_dev_update_fixture
    run "${LINUX_DIR}/dev-update" --fail-if-running
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Dev environment updated"* ]]
    [ "$(tail -n 1 "${FAKE_BIN_LOG}")" = "systemctl --user start dev-update.timer" ]
}

@test "dev-update dies on an unknown argument without doing anything" {
    setup_dev_update_fixture
    run "${LINUX_DIR}/dev-update" --bogus
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Usage: dev-update [--fail-if-running]"* ]]
    [ ! -s "${FAKE_BIN_LOG}" ]
    [ ! -e "${XDG_RUNTIME_DIR}/dev-update.lock" ]
}

@test "dev-update --help prints its usage and exits 0 without doing anything" {
    setup_dev_update_fixture
    run "${LINUX_DIR}/dev-update" --help
    [ "${status}" -eq 0 ]
    [ "${output}" = $'\n→ Usage: dev-update [--fail-if-running]' ]
    [ ! -s "${FAKE_BIN_LOG}" ]
    [ ! -e "${XDG_RUNTIME_DIR}/dev-update.lock" ]
}

@test "dev-update -h prints its usage and exits 0 without doing anything" {
    setup_dev_update_fixture
    run "${LINUX_DIR}/dev-update" -h
    [ "${status}" -eq 0 ]
    [ "${output}" = $'\n→ Usage: dev-update [--fail-if-running]' ]
    [ ! -s "${FAKE_BIN_LOG}" ]
    [ ! -e "${XDG_RUNTIME_DIR}/dev-update.lock" ]
}

@test "dev-update holds the lock while its steps run" {
    setup_dev_update_fixture
    # A second dev-update started from inside a step must find the lock held.
    write_fake_script "${HOME}/work/reference/claude/install" claude/install <<EOF
#!/bin/sh
${LINUX_DIR@Q}/dev-update > ${BATS_TEST_TMPDIR@Q}/nested.out 2>&1
printf 'nested dev-update exited %s\n' "\$?" >> "\${FAKE_BIN_LOG}"
EOF

    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    grep -qxF "nested dev-update exited 0" "${FAKE_BIN_LOG}"
    grep -qF "dev-update is already running" "${BATS_TEST_TMPDIR}/nested.out"
    run grep -qF "Running " "${BATS_TEST_TMPDIR}/nested.out"
    [ "${status}" -eq 1 ]
}

@test "the lock tests pass when whoever runs the suite has DEV_UPDATE_LOCKED=1 set" {
    run_this_suites_test_with "dev-update exits 0 without doing anything while another run holds the lock" DEV_UPDATE_LOCKED=1
    [ "${status}" -eq 0 ]
    [ "${lines[0]}" = "1..1" ]
    [[ "${lines[1]}" == "ok 1 "* ]]
}

@test "dev-update does not pass the lock file descriptor on to the steps it runs" {
    setup_dev_update_fixture
    # A process a step leaves behind keeps every fd it inherited, so an
    # inherited lock fd would keep the lock held after dev-update ends.
    write_fake_script "${HOME}/work/reference/claude/install" claude/install <<EOF
#!/bin/sh
for _fd in /proc/\$\$/fd/*; do
    case "\$(readlink "\${_fd}")" in
        *dev-update.lock) printf 'lock fd inherited\n' >> "\${FAKE_BIN_LOG}" ;;
    esac
done
printf 'claude/install ran\n' >> "\${FAKE_BIN_LOG}"
EOF

    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    grep -qxF "claude/install ran" "${FAKE_BIN_LOG}"
    run grep -qxF "lock fd inherited" "${FAKE_BIN_LOG}"
    [ "${status}" -eq 1 ]
}

@test "dev-update dies when XDG_RUNTIME_DIR is not set" {
    setup_dev_update_fixture
    run env -u XDG_RUNTIME_DIR "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"XDG_RUNTIME_DIR is not set"* ]]
}

@test "dev-update switches every reference repo to main and fast-forwards it, then runs each install step in order" {
    setup_dev_update_fixture
    cd "${BATS_TEST_TMPDIR}"

    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Dev environment updated"* ]]

    local _repo
    expected="$(
        for _repo in "${REFERENCE_REPOS[@]}"; do
            printf '%s\n' "git -C ${HOME}/work/reference/${_repo} rev-parse --show-toplevel"
            expected_reference_update "${_repo}"
        done
        printf '%s\n' \
            "systemctl --user daemon-reload" \
            "credfeto-setup-arch-desktop/install.d/dev-scripts"
        expected_published_step credfeto-global-pre-commit install
        expected_published_step claude install
        expected_published_step credfeto-ai-skills install
        expected_published_step credfeto-orchestrator install-claude-hooks
        printf '%s\n' \
            "update-dotnet-tools" \
            "systemctl --user start dev-update.timer"
    )"
    [ "$(logged_steps | mask_publish_names)" = "${expected}" ]
    refute_destructive_git
}

@test "dev-update dies on a reference clone with uncommitted changes, naming it, and runs nothing after" {
    setup_dev_update_fixture
    run env FAKE_GIT_DIRTY=cs-template "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Uncommitted changes in ${HOME}/work/reference/cs-template"* ]]
    [ "$(tail -n 1 "${FAKE_BIN_LOG}")" = "git -C ${HOME}/work/reference/cs-template status --porcelain" ]
    refute_destructive_git
}

@test "dev-update dies naming a reference directory that is not a git clone, and never switches or pulls it" {
    setup_dev_update_fixture
    run env FAKE_GIT_NOT_TOPLEVEL=cs-template "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"${HOME}/work/reference/cs-template exists but is not a git clone"* ]]
    [ "$(tail -n 1 "${FAKE_BIN_LOG}")" = "git -C ${HOME}/work/reference/cs-template rev-parse --show-toplevel" ]
    refute_fake_called '^git -C [^ ]+/cs-template (status|switch|pull)'
    refute_fake_called '^credfeto-setup-arch-desktop/install\.d/dev-scripts'
}

@test "dev-update dies if a reference clone cannot be switched to main, and runs nothing after" {
    setup_dev_update_fixture
    run env FAKE_EXIT_git_switch=1 "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to switch ${HOME}/work/reference/credfeto-setup-arch-desktop to main"* ]]
    [ "$(tail -n 1 "${FAKE_BIN_LOG}")" = "git -C ${HOME}/work/reference/credfeto-setup-arch-desktop switch main" ]
    refute_destructive_git
}

@test "dev-update warns and still completes when the systemd user reload fails" {
    setup_dev_update_fixture
    run env FAKE_EXIT_systemctl=1 "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Could not reload systemd user units"* ]]
    [[ "${output}" == *"Dev environment updated"* ]]
    assert_fake_called '^credfeto-setup-arch-desktop/install\.d/dev-scripts'
    assert_fake_called '^update-dotnet-tools'
}

@test "dev-update warns and still completes when starting the timer fails" {
    setup_dev_update_fixture
    run env FAKE_EXIT_systemctl_start=1 "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Could not start dev-update.timer"* ]]
    [[ "${output}" != *"Could not reload systemd user units"* ]]
    [[ "${output}" == *"Dev environment updated"* ]]
    [ "$(tail -n 1 "${FAKE_BIN_LOG}")" = "systemctl --user start dev-update.timer" ]
}

@test "dev-update starts the timer only once the lock is released" {
    setup_dev_update_fixture
    # The fake systemctl reports whether the lock is still held when the
    # timer is started; a timer started under the lock would fire at once
    # and have its service exit "already running".
    replace_fake systemctl <<EOF
#!/bin/sh
printf 'systemctl %s\n' "\$*" >> "\${FAKE_BIN_LOG}"
if [ "\$2" = "start" ]; then
    if flock -n ${XDG_RUNTIME_DIR@Q}/dev-update.lock true; then
        printf 'lock free at timer start\n' >> "\${FAKE_BIN_LOG}"
    else
        printf 'lock held at timer start\n' >> "\${FAKE_BIN_LOG}"
    fi
fi
[ "\$1" = "is-active" ] && [ "\$3" != "NetworkManager.service" ] && exit 1
exit 0
EOF

    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    grep -qxF "lock free at timer start" "${FAKE_BIN_LOG}"
}

@test "dev-update does not reload systemd if a pull fails" {
    setup_dev_update_fixture
    run env FAKE_EXIT_git_pull=1 "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    refute_fake_called '^systemctl --user daemon-reload'
}

@test "dev-update runs the reference clone's update-dotnet-tools, not the one on PATH, which acts from \$HOME" {
    setup_dev_update_fixture
    use_real_dotnet_tool_script "${HOME}/work/reference/credfeto-setup-arch-desktop" \
        settings/scripts/general/update-dotnet-tools
    cd "${BATS_TEST_TMPDIR}"
    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    assert_fake_called "^dotnet tool list --local PWD=${HOME}\$"
    refute_fake_called "^dotnet .* PWD=${BATS_TEST_TMPDIR}\$"
    [[ "${output}" == *"Running ${HOME}/work/reference/credfeto-setup-arch-desktop/settings/scripts/general/update-dotnet-tools..."* ]]
    refute_fake_called '^PATH '
}

@test "dev-update dies if update-dotnet-tools fails" {
    setup_dev_update_fixture
    run env FAKE_EXIT_update_dotnet_tools=1 "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to update dotnet tools"* ]]
    [[ "${output}" != *"Dev environment updated"* ]]
    refute_fake_called '^systemctl --user start '
}

@test "dev-update dies if a reference clone cannot be fast-forwarded, and runs nothing after" {
    setup_dev_update_fixture
    run env FAKE_EXIT_git_pull=1 "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to fast-forward ${HOME}/work/reference/credfeto-setup-arch-desktop"* ]]
    [ "$(tail -n 1 "${FAKE_BIN_LOG}")" = "git -C ${HOME}/work/reference/credfeto-setup-arch-desktop pull --ff-only" ]
    refute_destructive_git
}

@test "dev-update clones a missing reference repo over SSH before updating it" {
    setup_dev_update_fixture
    rm -rf "${HOME}/work/reference/cs-template"

    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Dev environment updated"* ]]

    local _ref="${HOME}/work/reference"
    grep -qxF "git clone git@github.com:credfeto/cs-template.git ${_ref}/cs-template" "${FAKE_BIN_LOG}"
    refute_fake_called 'https://'
    [ "$(grep -c '^git clone ' "${FAKE_BIN_LOG}")" -eq 1 ]
    [ "$(grep -n -m 1 -xF "git clone git@github.com:credfeto/cs-template.git ${_ref}/cs-template" "${FAKE_BIN_LOG}" | cut -d: -f1)" \
        -lt "$(grep -n -m 1 -xF "git -C ${_ref}/cs-template status --porcelain" "${FAKE_BIN_LOG}" | cut -d: -f1)" ]
}

@test "dev-update uses the reference tree DEV_REFERENCE_DIR points at" {
    setup_dev_update_fixture
    local _ref="${BATS_TEST_TMPDIR}/elsewhere"
    mv "${HOME}/work/reference" "${_ref}"

    run env DEV_REFERENCE_DIR="${_ref}" "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Publishing ${_ref}/claude to "* ]]
    [[ "${output}" == *"Running ${DEV_PUBLISH_DIR}/claude/install --system..."* ]]
    local _repo
    for _repo in "${REFERENCE_REPOS[@]}"; do
        grep -qxF "git -C ${_ref}/${_repo} pull --ff-only" "${FAKE_BIN_LOG}"
    done
    [ ! -e "${HOME}/work/reference" ]
}

@test "dev-update creates the reference tree when it is missing" {
    setup_dev_update_fixture
    # The fake clone copies from FAKE_CLONE_SOURCE into a parent that must
    # already exist, so this also proves dev-update creates the tree.
    cp -R "${HOME}/work/reference/." "${FAKE_CLONE_SOURCE}/"
    rm -rf "${HOME}/work/reference"

    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    [ "$(grep -c '^git clone git@github\.com:' "${FAKE_BIN_LOG}")" -eq "${#REFERENCE_REPOS[@]}" ]
    local _repo
    for _repo in "${REFERENCE_REPOS[@]}"; do
        grep -qxF "git clone $(expected_clone_url "${_repo}") ${HOME}/work/reference/${_repo}" "${FAKE_BIN_LOG}"
    done
    refute_fake_called 'https://'
}

@test "dev-update dies if cloning a missing reference repo fails" {
    setup_dev_update_fixture
    rm -rf "${HOME}/work/reference/credfeto-setup-arch-desktop"

    run env FAKE_EXIT_git=128 "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to clone credfeto-setup-arch-desktop"* ]]
    assert_fake_called '^git clone git@github\.com:credfeto/credfeto-setup-arch-desktop\.git '
    refute_fake_called '^git -C '
    refute_fake_called '^credfeto-setup-arch-desktop/install\.d/dev-scripts'
    refute_fake_called '^update-dotnet-tools'
}

@test "dev-update treats every install step failing as fatal" {
    local _index _failing _later
    for _index in "${!DEV_UPDATE_STEPS[@]}"; do
        _failing="${DEV_UPDATE_STEPS[_index]}"
        setup_dev_update_fixture
        make_logging_stub "${HOME}/work/reference" "${_failing}" 3

        run "${LINUX_DIR}/dev-update"
        [ "${status}" -eq 1 ]
        if [ "${_failing}" = "${DEV_UPDATE_STEPS[0]}" ]; then
            [[ "${output}" == *"Failed to run ${HOME}/work/reference/${_failing}"* ]]
        else
            [[ "${output}" == *"Failed to run ${DEV_PUBLISH_DIR}/${_failing}"* ]]
        fi
        for _later in "${DEV_UPDATE_STEPS[@]:_index+1}"; do
            refute_fake_called "^${_later//./\\.}( |$)"
        done
        refute_fake_called '^update-dotnet-tools'
        refute_fake_called '^systemctl --user start '

        rm -rf "${HOME}/work/reference" "${DEV_PUBLISH_DIR}"
    done
}

@test "dev-update dies if claude/install is missing or not executable" {
    local _break
    for _break in "rm" "chmod -x"; do
        setup_dev_update_fixture
        ${_break} "${HOME}/work/reference/claude/install"

        run "${LINUX_DIR}/dev-update"
        [ "${status}" -eq 1 ]
        [[ "${output}" == *"Not found or not executable: ${DEV_PUBLISH_DIR}/claude/install"* ]]
        refute_fake_called '^credfeto-ai-skills/install'
        refute_fake_called '^update-dotnet-tools'
        refute_fake_called '^systemctl --user start '

        rm -rf "${HOME}/work/reference" "${DEV_PUBLISH_DIR}"
    done
}
