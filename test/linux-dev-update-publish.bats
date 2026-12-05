#!/usr/bin/env bats
# Acceptance tests for settings/scripts/linux/dev-update publishing each
# reference clone as a root-owned snapshot under its publish lock, and running
# the installers from that snapshot.

load test_helper
load linux_helper

@test "dev-update runs a published installer with --system even when its text never mentions --system" {
    setup_dev_update_fixture
    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Running ${DEV_PUBLISH_DIR}/credfeto-orchestrator/install-claude-hooks --system..."* ]]
    assert_fake_called '^credfeto-orchestrator/install-claude-hooks --system$'
    assert_fake_called '^update-dotnet-tools$'

    # The published copy dev-update ran, not the reference clone, is the one whose text must lack --system.
    run grep -q -e '--system' "${DEV_PUBLISH_DIR}/credfeto-orchestrator/install-claude-hooks"
    [ "${status}" -eq 1 ]
}

@test "dev-update runs each system installer from its published snapshot, not the reference clone" {
    setup_dev_update_fixture
    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Running ${DEV_PUBLISH_DIR}/claude/install --system..."* ]]
    [[ "${output}" != *"Running ${HOME}/work/reference/claude/install"* ]]
    local _repo
    for _repo in credfeto-global-pre-commit claude credfeto-ai-skills credfeto-orchestrator; do
        [ -L "${DEV_PUBLISH_DIR}/${_repo}" ]
        [[ "$(readlink "${DEV_PUBLISH_DIR}/${_repo}")" =~ ^${_repo}-[0-9]{8}T[0-9]{6}\.[0-9]+Z$ ]]
        assert_fake_called "^git -C ${HOME}/work/reference/${_repo} archive --format=tar -o [^ ]+ tree-0\$"
        assert_fake_called "^sudo chown -R root:root ${DEV_PUBLISH_DIR}/${_repo}-[0-9]{8}T[0-9]{6}\\.[0-9]+Z\$"
    done
    [ ! -e "${DEV_PUBLISH_DIR}/credfeto-setup-arch-desktop" ]
    [ -x "${DEV_PUBLISH_DIR}/claude/install" ]
    [ ! -e "${DEV_PUBLISH_DIR}/.claude.tmp" ]
    # Each snapshot it switched to is kept, not cleaned up as unfinished.
    refute_fake_called '^sudo rm -rf '
}

@test "dev-update publishes snapshots with directories readable by all but writable only by their owner" {
    setup_dev_update_fixture
    mkdir -p "${HOME}/work/reference/claude/nested"
    chmod 777 "${HOME}/work/reference/claude/nested"
    printf 'data\n' > "${HOME}/work/reference/claude/nested/file"
    chmod 666 "${HOME}/work/reference/claude/nested/file"

    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    local _snapshot
    _snapshot="${DEV_PUBLISH_DIR}/$(readlink "${DEV_PUBLISH_DIR}/claude")"
    [ "$(stat -c '%a' "${_snapshot}")" = "755" ]
    [ "$(stat -c '%a' "${_snapshot}/nested")" = "755" ]
    [ "$(stat -c '%a' "${_snapshot}/nested/file")" = "644" ]
    [ "$(stat -c '%a' "${_snapshot}/install")" = "755" ]
}

@test "dev-update creates a publish directory every account can read even under a strict umask" {
    setup_dev_update_fixture

    run sh -c 'umask 077 && exec "$1"' sh "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    [ "$(stat -c '%a' "${DEV_PUBLISH_DIR}")" = "755" ]
    [ "$(stat -c '%a' "${DEV_PUBLISH_DIR}/$(readlink "${DEV_PUBLISH_DIR}/claude")")" = "755" ]
}

# The fake sudo logs the removal of a snapshot without running it, so the
# test asserts on the logged command rather than on the snapshot being gone.
# Each run publishes a different committed tree, as a run with nothing new
# keeps the snapshot it has.
@test "dev-update never prunes the snapshots of a sibling whose name starts with the repo's and a digit" {
    setup_dev_update_fixture
    # A sibling repo's current snapshot, named claude-2-<stamp>, which a looser
    # claude-<digit>...Z glob would also match.
    local _sibling="${DEV_PUBLISH_DIR}/claude-2-20000101T000000.000000000Z"
    mkdir -p "${_sibling}"
    ln -s "${_sibling##*/}" "${DEV_PUBLISH_DIR}/claude-2"
    # And one of claude's own, older than the two it keeps.
    local _old="${DEV_PUBLISH_DIR}/claude-20000101T000000.000000000Z"
    mkdir -p "${_old}"

    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    assert_fake_called "^sudo rm -rf ${_old}\$"
    refute_fake_called "^sudo rm -rf ${_sibling}\$"
    [ -d "${_sibling}" ]
    [ "$(readlink "${DEV_PUBLISH_DIR}/claude-2")" = "${_sibling##*/}" ]
}

@test "dev-update keeps the previous snapshot of a published repo and removes any older one" {
    setup_dev_update_fixture
    local _run _first _second _third
    for _run in 1 2 3; do
        run env FAKE_GIT_TREE="tree-${_run}" "${LINUX_DIR}/dev-update"
        [ "${status}" -eq 0 ]
        case "${_run}" in
            1) _first="$(readlink "${DEV_PUBLISH_DIR}/claude")" ;;
            2)
                _second="$(readlink "${DEV_PUBLISH_DIR}/claude")"
                refute_fake_called "^sudo rm -rf ${DEV_PUBLISH_DIR}/claude-"
                ;;
            3) _third="$(readlink "${DEV_PUBLISH_DIR}/claude")" ;;
        esac
    done

    [ "${_first}" != "${_second}" ]
    [ "${_second}" != "${_third}" ]
    # Through sudo although DEV_PUBLISH_DIR is writable, as each snapshot
    # belongs to root.
    [ -w "${DEV_PUBLISH_DIR}" ]
    assert_fake_called "^sudo rm -rf ${DEV_PUBLISH_DIR}/${_first}\$"
    refute_fake_called "^sudo rm -rf ${DEV_PUBLISH_DIR}/(${_second}|${_third})\$"
}

@test "dev-update dies, naming the snapshot, when removing an old snapshot fails, and runs nothing after it" {
    setup_dev_update_fixture
    local _old="${DEV_PUBLISH_DIR}/claude-20000101T000000.000000000Z"
    mkdir -p "${_old}"

    run env FAKE_SUDO_FAIL='^rm -rf .*/claude-' "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to remove the old snapshot ${_old}"* ]]
    refute_fake_called '^claude/install'
    refute_fake_called '^systemctl --user start '

    # The clean-up of an unfinished snapshot is disarmed once the link is
    # switched, so the die in the prune leaves the new, live snapshot alone:
    # the only removal is the failed one of the old snapshot.
    local _live
    _live="$(readlink "${DEV_PUBLISH_DIR}/claude")"
    [ "${_live}" != "${_old##*/}" ]
    [ "$(grep -c '^sudo rm -rf ' "${FAKE_BIN_LOG}")" -eq 1 ]
    assert_fake_called "^sudo rm -rf ${_old}\$"
    refute_fake_called "^sudo rm -rf ${DEV_PUBLISH_DIR}/${_live}\$"
    [[ "${output}" != *"unfinished snapshot"* ]]
}

@test "dev-update dies if publishing a reference repo fails, and runs nothing after it" {
    setup_dev_update_fixture
    run env FAKE_SUDO_FAIL='^chown -R root:root .*/claude-' "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"owned by root"* ]]
    assert_unswitched_snapshot_removed claude
    refute_fake_called '^claude/install'
    refute_fake_called '^update-dotnet-tools'
    refute_fake_called '^systemctl --user start '
}

@test "dev-update waits for the publish lock, then stops, naming it and publishing nothing, when another run never releases it" {
    setup_dev_update_fixture
    mkdir -p "${DEV_PUBLISH_DIR}"
    : > "$(publish_lock_file)"
    exec 7<"$(publish_lock_file)"
    flock -n 7

    run env RUN_LOCK_WAIT_SECONDS=1 "${LINUX_DIR}/dev-update"
    exec 7<&-
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Waiting up to 1s for another publish to release $(publish_lock_file)"* ]]
    [[ "${output}" == *"Timed out after 1s waiting for another publish to release $(publish_lock_file)"* ]]
    refute_any_publish
}

@test "dev-update waits for another run to release the publish lock, then publishes" {
    setup_dev_update_fixture
    mkdir -p "${DEV_PUBLISH_DIR}"
    : > "$(publish_lock_file)"
    # Released as soon as the run starts waiting for it.
    hold_lock_in_background "$(publish_lock_file)" 10 '^flock -w '
    fake_failing_tools flock

    run env RUN_LOCK_WAIT_SECONDS=30 "${LINUX_DIR}/dev-update"
    wait "${LOCK_HOLDER_PID}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Waiting up to 30s for another publish to release $(publish_lock_file)"* ]]
    [ -L "${DEV_PUBLISH_DIR}/credfeto-global-pre-commit" ]
    assert_fake_called '^credfeto-global-pre-commit/install'
}

@test "dev-update fails, naming the lock, when creating the publish lock fails" {
    setup_dev_update_fixture
    fake_failing_tools touch

    run env FAKE_TOOL_FAIL="^touch $(publish_lock_file)\$" "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to create $(publish_lock_file)"* ]]
    refute_any_publish
}

@test "dev-update fails, naming the lock, when making the publish lock readable fails" {
    setup_dev_update_fixture
    fake_failing_tools chmod

    run env FAKE_TOOL_FAIL="^chmod 0644 $(publish_lock_file)\$" "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to create $(publish_lock_file)"* ]]
    refute_any_publish
}

@test "dev-update dies, naming the repo, when a snapshot cannot be named, and publishes nothing" {
    setup_dev_update_fixture
    setup_fake_bin date

    run env FAKE_EXIT_date=1 "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to name a snapshot of credfeto-global-pre-commit"* ]]
    refute_any_publish
}

@test "dev-update dies, naming the snapshot, when creating the switch link fails, and runs nothing after it" {
    setup_dev_update_fixture
    fake_failing_tools ln mv

    run env FAKE_TOOL_FAIL='^ln -sfn ' "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to create a link to ${DEV_PUBLISH_DIR}/credfeto-global-pre-commit-"* ]]
    refute_fake_called '^mv -T '
    assert_unswitched_snapshot_removed credfeto-global-pre-commit
    refute_switch_or_install
}

@test "dev-update dies, naming the link, when switching it to the new snapshot fails, and runs nothing after it" {
    setup_dev_update_fixture
    fake_failing_tools mv

    run env FAKE_TOOL_FAIL='^mv -T ' "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to switch ${DEV_PUBLISH_DIR}/credfeto-global-pre-commit to ${DEV_PUBLISH_DIR}/credfeto-global-pre-commit-"* ]]
    # Only the unswitched snapshot is removed: no prune runs after a failed switch.
    [ "$(grep -c '^sudo rm -rf ' "${FAKE_BIN_LOG}")" -eq 1 ]
    assert_unswitched_snapshot_removed credfeto-global-pre-commit
    refute_switch_or_install
}

@test "dev-update removes the snapshot it was making when archiving the clone fails, and runs nothing after it" {
    setup_dev_update_fixture

    run env FAKE_EXIT_git_archive=1 "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to archive ${HOME}/work/reference/credfeto-global-pre-commit"* ]]
    assert_unswitched_snapshot_removed credfeto-global-pre-commit
    [ ! -e "${DEV_PUBLISH_DIR}/credfeto-global-pre-commit" ]
    refute_fake_called '^credfeto-global-pre-commit/install'
    refute_fake_called '^systemctl --user start '
}

@test "dev-update removes the snapshot it was making when extracting the archive fails, and runs nothing after it" {
    setup_dev_update_fixture
    fake_failing_tools tar

    run env FAKE_TOOL_FAIL='^tar -x ' "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to extract credfeto-global-pre-commit into ${DEV_PUBLISH_DIR}/credfeto-global-pre-commit-"* ]]
    assert_unswitched_snapshot_removed credfeto-global-pre-commit
    refute_switch_or_install
}

@test "dev-update removes the snapshot it was making when setting its permissions fails, and runs nothing after it" {
    setup_dev_update_fixture
    fake_failing_tools chmod

    run env FAKE_TOOL_FAIL='^chmod -R u=rwX,go=rX ' "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to set permissions on ${DEV_PUBLISH_DIR}/credfeto-global-pre-commit-"* ]]
    assert_unswitched_snapshot_removed credfeto-global-pre-commit
    refute_switch_or_install
}

@test "dev-update warns, still failing, when removing an unfinished snapshot fails" {
    setup_dev_update_fixture

    run env FAKE_EXIT_git_archive=1 FAKE_SUDO_FAIL='^rm -rf ' "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to archive ${HOME}/work/reference/credfeto-global-pre-commit"* ]]
    [[ "${output}" == *"Failed to remove the unfinished snapshot ${DEV_PUBLISH_DIR}/credfeto-global-pre-commit-"* ]]
    refute_fake_called '^systemctl --user start '
}

@test "dev-update dies, publishing nothing, when a folder stands where the publish link goes" {
    setup_dev_update_fixture
    local _link="${DEV_PUBLISH_DIR}/credfeto-global-pre-commit"
    mkdir -p "${_link}"
    : > "${_link}/hand-made"

    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"${_link} exists but is not a symlink; move it aside, then re-run"* ]]
    [ ! -L "${_link}" ]
    [ -f "${_link}/hand-made" ]
    [ -z "$(published_snapshots credfeto-global-pre-commit)" ]
    refute_fake_called '^git -C .* archive '
    refute_fake_called '^sudo rm -rf '
    refute_fake_called '^credfeto-global-pre-commit/install'
    refute_fake_called '^systemctl --user start '
}

@test "dev-update records the committed tree in a hidden file at the root of each snapshot" {
    setup_dev_update_fixture
    run env FAKE_GIT_TREE=tree-a "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    [ "$(cat "${DEV_PUBLISH_DIR}/claude/.published-tree")" = "tree-a" ]
}

@test "dev-update archives the tree it records, not HEAD" {
    setup_dev_update_fixture
    run env FAKE_GIT_TREE=tree-a "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    assert_fake_called "^git -C ${HOME}/work/reference/claude archive --format=tar -o [^ ]+ tree-a\$"
    refute_fake_called '^git -C .* archive .* HEAD$'
}

@test "dev-update publishes the tree it read even when HEAD moves while it waits for the publish lock" {
    setup_dev_update_fixture
    local _tree_file="${BATS_TEST_TMPDIR}/clone-tree"
    printf 'tree-before\n' > "${_tree_file}"
    mkdir -p "${DEV_PUBLISH_DIR}"
    : > "$(publish_lock_file)"
    # Released only once HEAD has moved, below.
    hold_lock_in_background "$(publish_lock_file)" 10 '^HEAD moved$'
    fake_failing_tools flock
    # Moves every clone's HEAD once the first publish has read its tree and
    # is waiting for the lock, then logs that it has, which releases the lock.
    (
        _tries=0
        until grep -q '^flock -w ' "${FAKE_BIN_LOG}" 2>/dev/null || [ "${_tries}" -ge 200 ]; do
            _tries=$((_tries + 1))
            sleep 0.05
        done
        printf 'tree-after\n' > "${_tree_file}"
        printf 'HEAD moved\n' >> "${FAKE_BIN_LOG}"
    ) > /dev/null 2>&1 3>&- &
    local _mover=$!

    run env FAKE_GIT_TREE_FILE="${_tree_file}" RUN_LOCK_WAIT_SECONDS=30 "${LINUX_DIR}/dev-update"
    wait "${_mover}"
    wait "${LOCK_HOLDER_PID}"
    [ "${status}" -eq 0 ]
    [ "$(cat "${DEV_PUBLISH_DIR}/credfeto-global-pre-commit/.published-tree")" = "tree-before" ]
    assert_fake_called "^git -C ${HOME}/work/reference/credfeto-global-pre-commit archive --format=tar -o [^ ]+ tree-before\$"
    refute_fake_called '^git -C .* archive .* HEAD$'
}

@test "dev-update keeps a snapshot that already holds the clone's committed tree, and still runs its installer" {
    setup_dev_update_fixture
    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    local _first
    _first="$(readlink "${DEV_PUBLISH_DIR}/claude")"
    : > "${FAKE_BIN_LOG}"

    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"${DEV_PUBLISH_DIR}/claude already holds the committed tree of ${HOME}/work/reference/claude; keeping it"* ]]
    [[ "${output}" != *"Publishing ${HOME}/work/reference/claude to "* ]]
    [ "$(readlink "${DEV_PUBLISH_DIR}/claude")" = "${_first}" ]
    [ "$(published_snapshots claude)" = "${_first}" ]
    refute_fake_called '^git -C .* archive '
    refute_fake_called '^sudo chown '
    refute_fake_called '^sudo rm -rf '
    assert_fake_called '^claude/install --system$'
    assert_fake_called '^systemctl --user start '
}

@test "dev-update publishes a new snapshot once the clone's committed tree changes" {
    setup_dev_update_fixture
    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    local _first
    _first="$(readlink "${DEV_PUBLISH_DIR}/claude")"

    run env FAKE_GIT_TREE=tree-1 "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    [ "$(readlink "${DEV_PUBLISH_DIR}/claude")" != "${_first}" ]
    [ "$(cat "${DEV_PUBLISH_DIR}/claude/.published-tree")" = "tree-1" ]
}

@test "dev-update replaces a snapshot that has no record of its tree" {
    setup_dev_update_fixture
    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    local _first
    _first="$(readlink "${DEV_PUBLISH_DIR}/claude")"
    # As a snapshot published before the record existed.
    rm "${DEV_PUBLISH_DIR}/${_first}/.published-tree"

    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    [ "$(readlink "${DEV_PUBLISH_DIR}/claude")" != "${_first}" ]
    [ -f "${DEV_PUBLISH_DIR}/claude/.published-tree" ]
}

@test "dev-update replaces a snapshot whose record of its tree is empty" {
    setup_dev_update_fixture
    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    local _first
    _first="$(readlink "${DEV_PUBLISH_DIR}/claude")"
    : > "${DEV_PUBLISH_DIR}/${_first}/.published-tree"

    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    [ "$(readlink "${DEV_PUBLISH_DIR}/claude")" != "${_first}" ]
    [ "$(cat "${DEV_PUBLISH_DIR}/claude/.published-tree")" = "tree-0" ]
}

@test "dev-update publishes a new snapshot when the publish link dangles" {
    setup_dev_update_fixture
    mkdir -p "${DEV_PUBLISH_DIR}"
    ln -s claude-20000101T000000.000000000Z "${DEV_PUBLISH_DIR}/claude"

    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Publishing ${HOME}/work/reference/claude to "* ]]
    [ "$(readlink "${DEV_PUBLISH_DIR}/claude")" != "claude-20000101T000000.000000000Z" ]
    [ -f "${DEV_PUBLISH_DIR}/claude/.published-tree" ]
    assert_fake_called '^claude/install --system$'
}

@test "dev-update dies, publishing nothing, when the clone's committed tree cannot be read" {
    setup_dev_update_fixture

    run env FAKE_EXIT_git_rev_parse_tree=1 "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to read the committed tree of ${HOME}/work/reference/credfeto-global-pre-commit"* ]]
    refute_any_publish
}

@test "dev-update removes the snapshot it was making when recording its tree fails, and runs nothing after it" {
    setup_dev_update_fixture
    fake_failing_tools tee

    run env FAKE_TOOL_FAIL='^tee .*/\.published-tree$' "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to record the published tree in ${DEV_PUBLISH_DIR}/credfeto-global-pre-commit-"* ]]
    assert_unswitched_snapshot_removed credfeto-global-pre-commit
    refute_switch_or_install
}

@test "dev-update refuses a snapshot name that already exists, leaving that folder alone" {
    setup_dev_update_fixture
    local _taken="${DEV_PUBLISH_DIR}/credfeto-global-pre-commit-20000101T000000.000000000Z"
    mkdir -p "${_taken}"
    : > "${_taken}/kept"
    setup_fake_bin date
    seed_fake_output date <<< "20000101T000000.000000000Z"

    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"${_taken} already exists; move it aside, then re-run"* ]]
    [ -f "${_taken}/kept" ]
    refute_fake_called '^sudo rm -rf '
    refute_fake_called '^credfeto-global-pre-commit/install'
}

@test "dev-update fails, naming the lock, when the publish lock cannot be opened" {
    setup_dev_update_fixture
    # touch and chmod report success but create nothing, so the lock the run
    # thinks it made is missing when it opens it, whatever uid runs the test.
    setup_fake_bin touch chmod

    run "${LINUX_DIR}/dev-update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to open $(publish_lock_file)"* ]]
    assert_fake_called "^touch $(publish_lock_file)\$"
    refute_any_publish
}
