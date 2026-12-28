#!/usr/bin/env bats
# Acceptance tests for settings/scripts/git/.

load test_helper

GIT_DIR_SCRIPTS="${SCRIPTS_DIR}/git"

setup() {
    export HOME="${BATS_TEST_TMPDIR}/home"
    mkdir -p "${HOME}"
    export GIT_AUTHOR_NAME="Test" GIT_AUTHOR_EMAIL="test@example.com"
    export GIT_COMMITTER_NAME="Test" GIT_COMMITTER_EMAIL="test@example.com"
    remove_codegraph_from_path
}

# Takes codegraph off PATH, so fetch cannot find the codegraph of whoever
# runs the suite and index the scratch repos with it. Each PATH directory
# holding a codegraph is swapped for a per-test directory of symlinks to
# everything else in it, so a codegraph installed beside git (in /usr/bin,
# say) does not take git with it. A test that wants one puts a fake on PATH
# afterwards. Fails when codegraph can still be found, or git can no longer
# be.
prepend_to_path() {
    export PATH="${1}:${PATH}"
}

remove_codegraph_from_path() {
    local _dir _source _shadow _kept="" _entries
    IFS=: read -r -a _entries <<< "${PATH}"
    for _dir in "${_entries[@]}"; do
        if [ -x "${_dir:-.}/codegraph" ]; then
            _source="$(cd "${_dir:-.}" && pwd)" || return 1
            _shadow="$(mktemp -d "${BATS_TEST_TMPDIR}/path-without-codegraph.XXXXXX")" || return 1
            ln -s "${_source}"/* "${_shadow}/" || return 1
            rm -f "${_shadow}/codegraph"
            _dir="${_shadow}"
        fi
        _kept="${_kept:+${_kept}:}${_dir}"
    done
    export PATH="${_kept}"
    hash -r
    ! command -v codegraph > /dev/null && command -v git > /dev/null
}

# Puts a fake codegraph on PATH that logs its arguments and the directory it
# ran in to $FAKE_BIN_LOG, and exits with FAKE_EXIT_codegraph (0 when unset).
# A successful init leaves the .codegraph/.gitignore the real one writes,
# which ignores the index but not itself.
setup_fake_codegraph() {
    ensure_fake_bin_dir
    : > "${FAKE_BIN_LOG}"
    replace_fake codegraph <<'EOF'
#!/bin/sh
printf 'codegraph %s (in %s)\n' "$*" "$(pwd)" >> "${FAKE_BIN_LOG}"
if [ "${FAKE_EXIT_codegraph:-0}" -eq 0 ] && [ "$1" = init ]; then
    mkdir -p .codegraph
    printf '*\n!.gitignore\n' > .codegraph/.gitignore
fi
exit "${FAKE_EXIT_codegraph:-0}"
EOF
}

# Prints how many lines of the repo's info/exclude are exactly /.codegraph.
# Usage: codegraph_exclude_count <repo>
codegraph_exclude_count() {
    if [ ! -e "$1/.git/info/exclude" ]; then
        echo 0
        return
    fi
    grep -cxF '/.codegraph' "$1/.git/info/exclude" || true
}

make_bare_remote_and_clone() {
    local _name="$1"
    local _remote="${BATS_TEST_TMPDIR}/remotes/${_name}.git"
    local _clone="${BATS_TEST_TMPDIR}/repos/${_name}"
    mkdir -p "$(dirname "${_remote}")"
    git init --quiet --bare "${_remote}"
    git clone --quiet "${_remote}" "${_clone}"
    git -C "${_clone}" commit --quiet --allow-empty -m "initial"
    git -C "${_clone}" push --quiet
}

# Clones a repo as make_bare_remote_and_clone does, points origin/HEAD at the
# remote's default branch, then leaves the clone on a new branch with no
# upstream, so fetch --switch-to-main skips the first rebase and goes straight
# to switching to the default branch. The default branch's name is left in
# DEFAULT_BRANCH_NAME.
# Usage: make_clone_on_feature_branch <name>
make_clone_on_feature_branch() {
    local _clone="${BATS_TEST_TMPDIR}/repos/$1"
    make_bare_remote_and_clone "$1"
    git -C "${_clone}" remote set-head origin --auto > /dev/null
    DEFAULT_BRANCH_NAME="$(git -C "${_clone}" rev-parse --abbrev-ref HEAD)"
    git -C "${_clone}" checkout --quiet -b feature
}

# Asserts the last fetch skipped repo-a, and only repo-a, for the given reason
# without finishing it.
# Usage: assert_skipped_repo_a <reason>
assert_skipped_repo_a() {
    [ "${status}" -eq 0 ] || return 1
    [[ "${output}" == *"0 repo(s) fetched, 1 repo(s) skipped"* ]] || return 1
    [[ "${output}" == *"⚠ Skipped repositories:"$'\n'"${BATS_TEST_TMPDIR}/repos/repo-a ($1)"* ]] || return 1
    [[ "${output}" != *"Done with"* ]]
}

# Asserts the last fetch skipped repo-a because a rebase, merge, cherry-pick,
# revert or bisect was already in progress, without starting or aborting a
# rebase there.
assert_skipped_operation_in_progress() {
    assert_skipped_repo_a "operation in progress" || return 1
    [[ "${output}" == *"A rebase, merge, cherry-pick, revert or bisect is already in progress in ${BATS_TEST_TMPDIR}/repos/repo-a"* ]] || return 1
    refute_fake_called ' rebase( |$)' || return 1
    refute_fake_called 'rebase --abort'
}

# Runs fetch over a single clone whose git fails the given arguments, and
# asserts it skipped the clone for the given reason without finishing it.
# Usage: assert_fetch_skips_when_git_fails <git-arguments> <reason>
assert_fetch_skips_when_git_fails() {
    make_bare_remote_and_clone repo-a
    fail_git_for "$1"
    cd "${BATS_TEST_TMPDIR}/repos" || return 1
    run "${GIT_DIR_SCRIPTS}/fetch"
    assert_skipped_repo_a "$2"
}

# Asserts the last fetch skipped repo-a because its git state could not be
# read, without reporting an operation in progress.
assert_skipped_unreadable_git_state() {
    assert_skipped_repo_a "could not read git state" || return 1
    [[ "${output}" == *"Could not read the git state of ${BATS_TEST_TMPDIR}/repos/repo-a"* ]] || return 1
    [[ "${output}" != *"operation in progress"* ]] || return 1
    [[ "${output}" != *"already in progress"* ]]
}

# Commits a .gitignore with the directory-only .codegraph/ line, as a repo
# that ignores its own index would have.
# Usage: commit_codegraph_gitignore <repo>
commit_codegraph_gitignore() {
    printf '%s\n' '.codegraph/' > "$1/.gitignore"
    git -C "$1" add .gitignore
    git -C "$1" commit --quiet -m "ignore codegraph"
}

# Asserts the last fetch skipped repo-a because the codegraph index could not
# be excluded, without starting codegraph init or leaving an index behind.
assert_skipped_before_codegraph_init() {
    assert_skipped_repo_a "could not exclude codegraph index" || return 1
    [[ "${output}" == *"Could not exclude the codegraph index for ${BATS_TEST_TMPDIR}/repos/repo-a"* ]] || return 1
    [[ "${output}" != *"could not initialise codegraph"* ]] || return 1
    refute_fake_called '^codegraph' || return 1
    [ ! -e "${BATS_TEST_TMPDIR}/repos/repo-a/.codegraph" ]
}

# Has neither the version nor the allowPrerelease an update writes, and a key
# an update must keep.
ORIGINAL_GLOBAL_JSON='{"sdk":{"version":"11.0.0","rollForward":"latestFeature"}}'

# Runs update-dotnet-sdk against a repo holding ORIGINAL_GLOBAL_JSON, with
# git, dotnet and any other given tools faked, dotnet listing the given SDK
# versions, and TMPDIR a directory of its own, so a temporary file left
# behind can be seen. A FAKE_EXIT_<tool> set on the call reaches the fakes.
# Usage: run_update_dotnet_sdk <sdk-versions> [<tool> ...]
run_update_dotnet_sdk() {
    local _versions="$1"
    shift
    # The fixture is set up with the real tools, before any are faked.
    mkdir -p "${BATS_TEST_TMPDIR}/repo" "${BATS_TEST_TMPDIR}/tmp"
    printf '%s' "${ORIGINAL_GLOBAL_JSON}" > "${BATS_TEST_TMPDIR}/repo/global.json"
    cd "${BATS_TEST_TMPDIR}/repo" || exit
    setup_fake_bin git dotnet "$@"
    seed_fake_output dotnet <<< "${_versions}"

    run env DOTNET_PREVIEW_VERSION=11 TMPDIR="${BATS_TEST_TMPDIR}/tmp" "${GIT_DIR_SCRIPTS}/update-dotnet-sdk"
}

# Asserts the last run died with the given message, left global.json exactly
# as it was, left no temporary file behind and committed nothing.
# Usage: assert_global_json_kept <message>
assert_global_json_kept() {
    [ "${status}" -eq 1 ] || return 1
    [[ "${output}" == *"$1"* ]] || return 1
    [ "$(cat "${BATS_TEST_TMPDIR}/repo/global.json")" = "${ORIGINAL_GLOBAL_JSON}" ] || return 1
    [ -z "$(ls -A "${BATS_TEST_TMPDIR}/tmp")" ] || return 1
    refute_fake_called '^git '
}

# Asserts the last run set global.json to the given SDK version and
# allowPrerelease, kept its other keys, left no temporary file behind, then
# committed and pushed it, skipping the hooks.
# Usage: assert_global_json_updated_and_committed <sdk-version> <allow-prerelease>
assert_global_json_updated_and_committed() {
    local _global_json="${BATS_TEST_TMPDIR}/repo/global.json"
    [ "${status}" -eq 0 ] || return 1
    [ "$(jq -r '.sdk.version' "${_global_json}")" = "$1" ] || return 1
    [ "$(jq -r '.sdk.allowPrerelease' "${_global_json}")" = "$2" ] || return 1
    [ "$(jq -r '.sdk.rollForward' "${_global_json}")" = "latestFeature" ] || return 1
    [ -z "$(ls -A "${BATS_TEST_TMPDIR}/tmp")" ] || return 1
    assert_fake_called "^git add ${_global_json}$" || return 1
    assert_fake_called "^git commit ${_global_json} -mUpdated DotNet SDK to $1 -n$" || return 1
    assert_fake_called '^git push --no-verify$'
}

# ── fetch ────────────────────────────────────────────────────────────────────

@test "fetch dies on an unrecognised argument" {
    run "${GIT_DIR_SCRIPTS}/fetch" --bogus
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Unknown argument: --bogus"* ]]
}

@test "fetch fetches and rebases every repo found under the current directory" {
    make_bare_remote_and_clone repo-a
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
}

@test "fetch does not exclude a repo whose path merely contains \"cache\", only ones under a literal .cache directory" {
    make_bare_remote_and_clone mycache-tools
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
}

@test "fetch skips a repo with no configured origin" {
    mkdir -p "${BATS_TEST_TMPDIR}/repos/no-origin"
    git init --quiet "${BATS_TEST_TMPDIR}/repos/no-origin"
    git -C "${BATS_TEST_TMPDIR}/repos/no-origin" commit --quiet --allow-empty -m "initial"
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"0 repo(s) fetched, 1 repo(s) skipped"* ]]
    [[ "${output}" == *"could not determine origin"* ]]
}

@test "fetch skips a repo it cannot fetch" {
    assert_fetch_skips_when_git_fails "fetch --prune --prune-tags" "could not fetch"
    [[ "${output}" == *"Could not fetch ${BATS_TEST_TMPDIR}/repos/repo-a"* ]]
}

@test "fetch skips a repo whose remote refs cannot be updated" {
    assert_fetch_skips_when_git_fails "remote update origin --prune" "could not update remote refs"
    [[ "${output}" == *"Could not update remote refs for ${BATS_TEST_TMPDIR}/repos/repo-a"* ]]
}

@test "fetch skips a repo whose status cannot be read" {
    assert_fetch_skips_when_git_fails "status --porcelain" "could not read status"
    [[ "${output}" == *"Could not read status for ${BATS_TEST_TMPDIR}/repos/repo-a"* ]]
}

@test "fetch removes its repo list when it is sent SIGTERM" {
    mkdir -p "${BATS_TEST_TMPDIR}/repos/repo-a/.git"
    local _tmp="${BATS_TEST_TMPDIR}/tmp"
    mkdir -p "${_tmp}"
    # A git that sends fetch SIGTERM when asked to fetch, as a Ctrl-C during
    # a slow fetch would, and succeeds at everything else.
    replace_fake git <<'EOF'
#!/bin/sh
case " $* " in
    *" fetch "*)
        kill -TERM "${PPID}"
        ;;
esac
exit 0
EOF
    cd "${BATS_TEST_TMPDIR}/repos"

    TMPDIR="${_tmp}" run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -ne 0 ]
    [[ "${output}" != *"repo(s) fetched"* ]]
    [ -z "$(ls -A "${_tmp}")" ]
}

@test "fetch skips a repo whose rebase fails, after aborting the rebase" {
    make_bare_remote_and_clone repo-a
    fail_git_for ' rebase '
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    assert_skipped_repo_a "could not rebase"
    [[ "${output}" == *"Could not rebase ${BATS_TEST_TMPDIR}/repos/repo-a"* ]]
    assert_fake_called 'rebase --abort$'
}

@test "fetch does not abort a rebase that succeeded" {
    make_bare_remote_and_clone repo-a
    fake_git
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
    assert_fake_called ' rebase$'
    refute_fake_called 'rebase --abort'
}

@test "fetch skips a clean repo with a rebase in progress on a branch with an upstream, without aborting it" {
    make_bare_remote_and_clone repo-a
    mkdir "${BATS_TEST_TMPDIR}/repos/repo-a/.git/rebase-apply"
    fake_git
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    assert_skipped_operation_in_progress
}

@test "fetch skips a repo whose operation state cannot be read, without rebasing it" {
    make_bare_remote_and_clone repo-a
    fail_git_for "rev-parse --path-format=absolute --git-path rebase-merge"
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    assert_skipped_unreadable_git_state
    refute_fake_called ' rebase( |$)'
}

@test "fetch skips a clean repo with a paused cherry-pick sequence on a branch with an upstream, without rebasing it" {
    local _clone="${BATS_TEST_TMPDIR}/repos/repo-a"
    make_bare_remote_and_clone repo-a
    # Picking two commits, the first of which conflicts, then committing the
    # resolution leaves the sequence paused, with the second still to pick,
    # and a clean tree.
    git -C "${_clone}" checkout --quiet -b picks
    printf 'picked\n' > "${_clone}/conflict.txt"
    git -C "${_clone}" add conflict.txt
    git -C "${_clone}" commit --quiet -m "first pick"
    git -C "${_clone}" commit --quiet --allow-empty -m "second pick"
    git -C "${_clone}" checkout --quiet -
    printf 'local\n' > "${_clone}/conflict.txt"
    git -C "${_clone}" add conflict.txt
    git -C "${_clone}" commit --quiet -m "local work"
    if git -C "${_clone}" cherry-pick --allow-empty picks~1 picks > /dev/null 2>&1; then
        false
    fi
    git -C "${_clone}" add conflict.txt
    git -C "${_clone}" commit --quiet --no-edit
    [ -d "${_clone}/.git/sequencer" ]
    [ -z "$(git -C "${_clone}" status --porcelain)" ]
    fake_git
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    assert_skipped_operation_in_progress
    [ -d "${_clone}/.git/sequencer" ]
}

@test "fetch --switch-to-main leaves a clean repo with a merge in progress on its branch" {
    local _clone="${BATS_TEST_TMPDIR}/repos/repo-a"
    make_clone_on_feature_branch repo-a
    git -C "${_clone}" checkout --quiet -b side
    git -C "${_clone}" commit --quiet --allow-empty -m "side work"
    git -C "${_clone}" checkout --quiet feature
    git -C "${_clone}" merge --quiet --no-ff --no-commit side > /dev/null 2>&1
    [ -f "${_clone}/.git/MERGE_HEAD" ]
    [ -z "$(git -C "${_clone}" status --porcelain)" ]
    fake_git
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch" --switch-to-main
    assert_skipped_operation_in_progress
    refute_fake_called 'checkout'
    [ "$(git -C "${_clone}" symbolic-ref --short HEAD)" = "feature" ]
    [ -f "${_clone}/.git/MERGE_HEAD" ]
}

@test "fetch --switch-to-main leaves a clean repo mid-bisect where it stopped" {
    local _clone="${BATS_TEST_TMPDIR}/repos/repo-a" _stopped_at
    make_clone_on_feature_branch repo-a
    git -C "${_clone}" commit --quiet --allow-empty -m "second"
    git -C "${_clone}" commit --quiet --allow-empty -m "third"
    git -C "${_clone}" bisect start HEAD HEAD~2 > /dev/null 2>&1
    [ -f "${_clone}/.git/BISECT_LOG" ]
    [ -z "$(git -C "${_clone}" status --porcelain)" ]
    _stopped_at="$(git -C "${_clone}" rev-parse HEAD)"
    fake_git
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch" --switch-to-main
    assert_skipped_operation_in_progress
    refute_fake_called 'checkout'
    [ -f "${_clone}/.git/BISECT_LOG" ]
    [ "$(git -C "${_clone}" rev-parse HEAD)" = "${_stopped_at}" ]
}

@test "fetch --switch-to-main leaves an interactive rebase paused on edit where it stopped" {
    local _clone="${BATS_TEST_TMPDIR}/repos/repo-a" _stopped_at
    make_clone_on_feature_branch repo-a
    git -C "${_clone}" commit --quiet --allow-empty -m "feature work"
    GIT_SEQUENCE_EDITOR="sed -i 's/^pick/edit/'" git -C "${_clone}" rebase --quiet -i HEAD~1 > /dev/null 2>&1
    [ -d "${_clone}/.git/rebase-merge" ]
    [ -z "$(git -C "${_clone}" status --porcelain)" ]
    _stopped_at="$(git -C "${_clone}" rev-parse HEAD)"
    fake_git
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch" --switch-to-main
    assert_skipped_operation_in_progress
    refute_fake_called 'checkout'
    [ -d "${_clone}/.git/rebase-merge" ]
    [ "$(git -C "${_clone}" rev-parse HEAD)" = "${_stopped_at}" ]
}

@test "fetch --switch-to-main switches a repo whose feature branch rebase fails to the default branch, after aborting the rebase" {
    local _clone="${BATS_TEST_TMPDIR}/repos/repo-a" _other="${BATS_TEST_TMPDIR}/other" _feature_head
    make_clone_on_feature_branch repo-a
    # The feature branch and the remote's default branch change the same
    # line, so rebasing the feature branch onto it conflicts for real.
    git -C "${_clone}" branch --quiet --set-upstream-to "origin/${DEFAULT_BRANCH_NAME}"
    printf 'feature\n' > "${_clone}/conflict.txt"
    git -C "${_clone}" add conflict.txt
    git -C "${_clone}" commit --quiet -m "feature work"
    _feature_head="$(git -C "${_clone}" rev-parse HEAD)"
    git clone --quiet "${BATS_TEST_TMPDIR}/remotes/repo-a.git" "${_other}"
    printf 'upstream\n' > "${_other}/conflict.txt"
    git -C "${_other}" add conflict.txt
    git -C "${_other}" commit --quiet -m "upstream work"
    git -C "${_other}" push --quiet
    fake_git
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch" --switch-to-main
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Could not rebase feature in ${_clone}; switching to ${DEFAULT_BRANCH_NAME} anyway."* ]]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
    assert_fake_called 'rebase --abort$'
    assert_fake_called "checkout ${DEFAULT_BRANCH_NAME}$"
    [ "$(git -C "${_clone}" symbolic-ref --short HEAD)" = "${DEFAULT_BRANCH_NAME}" ]
    [ "$(git -C "${_clone}" rev-parse HEAD)" = "$(git -C "${_clone}" rev-parse "origin/${DEFAULT_BRANCH_NAME}")" ]
    [ "$(git -C "${_clone}" rev-parse feature)" = "${_feature_head}" ]
}

@test "fetch --switch-to-main skips a repo whose feature branch rebase fails when its git state then cannot be read, without switching it" {
    local _clone="${BATS_TEST_TMPDIR}/repos/repo-a" _real_git
    make_clone_on_feature_branch repo-a
    git -C "${_clone}" branch --quiet --set-upstream-to "origin/${DEFAULT_BRANCH_NAME}"
    _real_git="$(command -v git)"
    # The rebase fails, and the state read that follows it fails too, while
    # the read made before the rebase still works.
    replace_fake git <<EOF
#!/bin/sh
printf 'git %s\n' "\$*" >> "\${FAKE_BIN_LOG}"
case " \$* " in
    *" rebase --abort ") ;;
    *" rebase ") exit 1 ;;
    *"--git-path rebase-merge"*) if grep -q ' rebase\$' "\${FAKE_BIN_LOG}"; then exit 1; fi ;;
esac
exec "${_real_git}" "\$@"
EOF
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch" --switch-to-main
    assert_skipped_unreadable_git_state
    assert_fake_called 'rebase --abort$'
    refute_fake_called 'checkout'
    [ "$(git -C "${_clone}" symbolic-ref --short HEAD)" = feature ]
}

@test "fetch --switch-to-main skips a repo on the default branch whose rebase fails, after aborting the rebase" {
    make_bare_remote_and_clone repo-a
    git -C "${BATS_TEST_TMPDIR}/repos/repo-a" remote set-head origin --auto > /dev/null
    fail_git_for ' rebase '
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch" --switch-to-main
    assert_skipped_repo_a "could not rebase"
    [[ "${output}" == *"Could not rebase ${BATS_TEST_TMPDIR}/repos/repo-a"* ]]
    assert_fake_called 'rebase --abort$'
    refute_fake_called 'checkout'
}

@test "fetch --switch-to-main skips a repo that cannot switch to the default branch" {
    make_clone_on_feature_branch repo-a
    fail_git_for ' checkout '
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch" --switch-to-main
    assert_skipped_repo_a "could not switch to ${DEFAULT_BRANCH_NAME}"
    [[ "${output}" == *"Could not switch to ${DEFAULT_BRANCH_NAME} in ${BATS_TEST_TMPDIR}/repos/repo-a"* ]]
}

@test "fetch --switch-to-main skips a repo whose default branch rebase fails, after aborting the rebase" {
    make_clone_on_feature_branch repo-a
    fail_git_for ' rebase '
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch" --switch-to-main
    assert_skipped_repo_a "could not rebase ${DEFAULT_BRANCH_NAME}"
    [[ "${output}" == *"Could not rebase ${DEFAULT_BRANCH_NAME} in ${BATS_TEST_TMPDIR}/repos/repo-a"* ]]
    assert_fake_called "checkout ${DEFAULT_BRANCH_NAME}$"
    assert_fake_called 'rebase --abort$'
}

@test "fetch --switch-to-main rebases the default branch without aborting it" {
    make_clone_on_feature_branch repo-a
    fake_git
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch" --switch-to-main
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
    [ "$(git -C "${BATS_TEST_TMPDIR}/repos/repo-a" rev-parse --abbrev-ref HEAD)" = "${DEFAULT_BRANCH_NAME}" ]
    assert_fake_called ' rebase$'
    refute_fake_called 'rebase --abort'
}

@test "fetch --switch-to-main does not rebase a default branch with no upstream" {
    make_clone_on_feature_branch repo-a
    git -C "${BATS_TEST_TMPDIR}/repos/repo-a" branch --unset-upstream "${DEFAULT_BRANCH_NAME}"
    fake_git
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch" --switch-to-main
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"No valid upstream for ${DEFAULT_BRANCH_NAME}. Skipping rebase."* ]]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
    [ "$(git -C "${BATS_TEST_TMPDIR}/repos/repo-a" symbolic-ref --short HEAD)" = "${DEFAULT_BRANCH_NAME}" ]
    refute_fake_called ' rebase$'
}

@test "fetch --switch-to-main switches a clean repo whose current branch cannot be read to the default branch" {
    make_clone_on_feature_branch repo-a
    fail_git_for "rev-parse --abbrev-ref HEAD"
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch" --switch-to-main
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Could not determine current branch for ${BATS_TEST_TMPDIR}/repos/repo-a."* ]]
    [[ "${output}" == *"Switching to ${DEFAULT_BRANCH_NAME} branch..."* ]]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
    [[ "${output}" != *"Skipped repositories:"* ]]
    [ "$(git -C "${BATS_TEST_TMPDIR}/repos/repo-a" symbolic-ref --short HEAD)" = "${DEFAULT_BRANCH_NAME}" ]
}

@test "fetch --switch-to-main does not switch a repo with pending changes whose current branch cannot be read" {
    make_clone_on_feature_branch repo-a
    printf 'pending\n' > "${BATS_TEST_TMPDIR}/repos/repo-a/pending.txt"
    fail_git_for "rev-parse --abbrev-ref HEAD"
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch" --switch-to-main
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Pending changes in working folder. Skipping switch to ${DEFAULT_BRANCH_NAME}."* ]]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
    [ "$(git -C "${BATS_TEST_TMPDIR}/repos/repo-a" symbolic-ref --short HEAD)" = "feature" ]
}

@test "fetch initialises codegraph in a repo without a .codegraph index and still counts it as fetched" {
    make_bare_remote_and_clone repo-a
    setup_fake_codegraph
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Initialising codegraph for ${BATS_TEST_TMPDIR}/repos/repo-a..."* ]]
    [[ "${output}" == *"Done with ${BATS_TEST_TMPDIR}/repos/repo-a"* ]]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
    grep -qxF "codegraph init (in ${BATS_TEST_TMPDIR}/repos/repo-a)" "${FAKE_BIN_LOG}"
    [ "$(codegraph_exclude_count "${BATS_TEST_TMPDIR}/repos/repo-a")" -eq 1 ]
    [ -z "$(git -C "${BATS_TEST_TMPDIR}/repos/repo-a" status --porcelain)" ]
}

@test "fetch does not list /.codegraph twice when info/exclude already excludes it" {
    make_bare_remote_and_clone repo-a
    mkdir -p "${BATS_TEST_TMPDIR}/repos/repo-a/.git/info"
    printf '%s\n' '# kept' '/.codegraph' > "${BATS_TEST_TMPDIR}/repos/repo-a/.git/info/exclude"
    setup_fake_codegraph
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
    assert_fake_called '^codegraph init '
    [ "$(codegraph_exclude_count "${BATS_TEST_TMPDIR}/repos/repo-a")" -eq 1 ]
    grep -qxF '# kept' "${BATS_TEST_TMPDIR}/repos/repo-a/.git/info/exclude"
}

@test "fetch adds /.codegraph once when info/exclude only has the directory-only .codegraph/ line" {
    local _repo="${BATS_TEST_TMPDIR}/repos/repo-a"
    make_bare_remote_and_clone repo-a
    mkdir -p "${_repo}/.git/info"
    printf '%s\n' '.codegraph/' > "${_repo}/.git/info/exclude"
    ln -s "${BATS_TEST_TMPDIR}/missing-index" "${_repo}/.codegraph"
    setup_fake_codegraph
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"No pending changes in working folder. Rebasing..."* ]]
    [ "$(codegraph_exclude_count "${_repo}")" -eq 1 ]
    grep -qxF '.codegraph/' "${_repo}/.git/info/exclude"
    [ -z "$(git -C "${_repo}" status --porcelain)" ]
}

@test "fetch adds nothing to info/exclude when the repo's .gitignore already ignores its .codegraph directory" {
    local _repo="${BATS_TEST_TMPDIR}/repos/repo-a"
    make_bare_remote_and_clone repo-a
    commit_codegraph_gitignore "${_repo}"
    mkdir "${_repo}/.codegraph"
    : > "${_repo}/.codegraph/codegraph.db"
    setup_fake_codegraph
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
    [ "$(codegraph_exclude_count "${_repo}")" -eq 0 ]
    [ -z "$(git -C "${_repo}" status --porcelain)" ]
}

@test "fetch adds /.codegraph when the repo's directory-only .gitignore line does not ignore its .codegraph symlink" {
    local _repo="${BATS_TEST_TMPDIR}/repos/repo-a"
    make_bare_remote_and_clone repo-a
    commit_codegraph_gitignore "${_repo}"
    ln -s "${BATS_TEST_TMPDIR}/missing-index" "${_repo}/.codegraph"
    setup_fake_codegraph
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
    [ "$(codegraph_exclude_count "${_repo}")" -eq 1 ]
    [ -z "$(git -C "${_repo}" status --porcelain)" ]
}

@test "fetch skips a repo whose ignore rules cannot be checked for the codegraph index" {
    make_bare_remote_and_clone repo-a
    setup_fake_codegraph
    fail_git_for " check-ignore " 128
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    assert_skipped_before_codegraph_init
    [ "$(codegraph_exclude_count "${BATS_TEST_TMPDIR}/repos/repo-a")" -eq 0 ]
}

@test "fetch adds /.codegraph on its own line when info/exclude does not end in a newline" {
    make_bare_remote_and_clone repo-a
    mkdir -p "${BATS_TEST_TMPDIR}/repos/repo-a/.git/info"
    printf '%s' '# no newline' > "${BATS_TEST_TMPDIR}/repos/repo-a/.git/info/exclude"
    setup_fake_codegraph
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [ "$(codegraph_exclude_count "${BATS_TEST_TMPDIR}/repos/repo-a")" -eq 1 ]
    grep -qxF '# no newline' "${BATS_TEST_TMPDIR}/repos/repo-a/.git/info/exclude"
    [ -z "$(git -C "${BATS_TEST_TMPDIR}/repos/repo-a" status --porcelain)" ]
}

@test "fetch still rebases a repo on the run after it initialised codegraph there" {
    make_bare_remote_and_clone repo-a
    setup_fake_codegraph
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Initialising codegraph for ${BATS_TEST_TMPDIR}/repos/repo-a..."* ]]
    grep -qxF "codegraph init (in ${BATS_TEST_TMPDIR}/repos/repo-a)" "${FAKE_BIN_LOG}"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"Pending changes"* ]]
    [[ "${output}" == *"No pending changes in working folder. Rebasing..."* ]]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
}

@test "fetch skips a repo whose codegraph index cannot be excluded" {
    make_bare_remote_and_clone repo-a
    setup_fake_codegraph
    fail_git_for "rev-parse --path-format=absolute --git-path info/exclude"
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    assert_skipped_before_codegraph_init
}

@test "fetch excludes the codegraph index in a git directory kept outside the work tree" {
    local _git_dir="${BATS_TEST_TMPDIR}/gitdirs/repo-a"
    make_bare_remote_and_clone origin-only
    mkdir -p "$(dirname "${_git_dir}")"
    git clone --quiet --separate-git-dir "${_git_dir}" "${BATS_TEST_TMPDIR}/remotes/origin-only.git" "${BATS_TEST_TMPDIR}/repos/repo-a"
    rm -rf "${BATS_TEST_TMPDIR}/repos/origin-only"
    [[ "$(git -C "${BATS_TEST_TMPDIR}/repos/repo-a" rev-parse --git-path info/exclude)" == /* ]]
    setup_fake_codegraph
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
    grep -qxF "codegraph init (in ${BATS_TEST_TMPDIR}/repos/repo-a)" "${FAKE_BIN_LOG}"
    [ "$(grep -cxF '/.codegraph' "${_git_dir}/info/exclude")" -eq 1 ]
    [ -z "$(git -C "${BATS_TEST_TMPDIR}/repos/repo-a" status --porcelain)" ]
}

@test "fetch skips a repo whose info directory cannot be created" {
    make_bare_remote_and_clone repo-a
    rm -rf "${BATS_TEST_TMPDIR}/repos/repo-a/.git/info"
    : > "${BATS_TEST_TMPDIR}/repos/repo-a/.git/info"
    setup_fake_codegraph
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    assert_skipped_before_codegraph_init
}

# The info/exclude path the git make_unwritable_exclude wraps hands fetch: a
# folder, which no uid can append to.
unwritable_exclude() {
    printf '%s/unwritable-exclude' "${BATS_TEST_TMPDIR}"
}

# Wraps git so that asking it where info/exclude is names the folder
# unwritable_exclude prints, while git itself, and every other call, still
# uses the real info/exclude; git cannot read a folder in its place. The folder
# holds a placeholder file, so it is not empty on any filesystem and fetch
# goes on to read its last byte. Fakes the tail fetch reads that byte with,
# printing the given output.
# Usage: make_unwritable_exclude <last-byte-output>
make_unwritable_exclude() {
    local _real_git _exclude
    _real_git="$(type -P git)"
    _exclude="$(unwritable_exclude)"
    mkdir "${_exclude}"
    : > "${_exclude}/placeholder"
    replace_fake git <<EOF
#!/bin/sh
case "\$*" in
    *'rev-parse --path-format=absolute --git-path info/exclude')
        printf '%s\n' ${_exclude@Q}
        exit 0
        ;;
esac
exec ${_real_git@Q} "\$@"
EOF
    setup_fake_bin tail
    seed_fake_output tail <<< "$1"
}

# Asserts fetch read the last byte of the folder make_unwritable_exclude put
# in place of info/exclude, and wrote nothing into it: it still holds only its
# placeholder.
assert_unwritable_exclude_untouched() {
    assert_fake_called "^tail -c 1 $(unwritable_exclude)\$" || return 1
    [ "$(ls -A "$(unwritable_exclude)")" = placeholder ]
}

@test "fetch skips a repo whose info/exclude cannot take the newline it lacks" {
    make_bare_remote_and_clone repo-a
    # A last byte that is not a newline, so the newline is the first write.
    make_unwritable_exclude '#'
    setup_fake_codegraph
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    assert_skipped_before_codegraph_init
    assert_unwritable_exclude_untouched
}

@test "fetch skips a repo whose info/exclude cannot have /.codegraph appended" {
    make_bare_remote_and_clone repo-a
    # A last byte that is a newline, so the append is the first write.
    make_unwritable_exclude ''
    setup_fake_codegraph
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    assert_skipped_before_codegraph_init
    assert_unwritable_exclude_untouched
}

@test "fetch initialises codegraph on the run after it could not exclude the index" {
    make_bare_remote_and_clone repo-a
    setup_fake_codegraph
    fail_git_for "rev-parse --path-format=absolute --git-path info/exclude"
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"repo-a (could not exclude codegraph index)"* ]]
    refute_fake_called '^codegraph'
    [ ! -e "${BATS_TEST_TMPDIR}/repos/repo-a/.codegraph" ]
    rm "${FAKE_BIN_DIR}/git"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
    grep -qxF "codegraph init (in ${BATS_TEST_TMPDIR}/repos/repo-a)" "${FAKE_BIN_LOG}"
    [ "$(codegraph_exclude_count "${BATS_TEST_TMPDIR}/repos/repo-a")" -eq 1 ]
    [ -z "$(git -C "${BATS_TEST_TMPDIR}/repos/repo-a" status --porcelain)" ]
}

@test "fetch initialises codegraph in every repo when init reads its stdin" {
    make_bare_remote_and_clone repo-a
    make_bare_remote_and_clone repo-b
    replace_fake codegraph <<'EOF'
#!/bin/sh
cat > /dev/null
printf 'codegraph %s (in %s)\n' "$*" "$(pwd)" >> "${FAKE_BIN_LOG}"
EOF
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"2 repo(s) fetched, 0 repo(s) skipped"* ]]
    grep -qxF "codegraph init (in ${BATS_TEST_TMPDIR}/repos/repo-a)" "${FAKE_BIN_LOG}"
    grep -qxF "codegraph init (in ${BATS_TEST_TMPDIR}/repos/repo-b)" "${FAKE_BIN_LOG}"
}

@test "fetch excludes but does not initialise a .codegraph index that already exists" {
    make_bare_remote_and_clone repo-a
    mkdir "${BATS_TEST_TMPDIR}/repos/repo-a/.codegraph"
    setup_fake_codegraph
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
    [[ "${output}" != *"Initialising codegraph"* ]]
    refute_fake_called '^codegraph'
    [ "$(codegraph_exclude_count "${BATS_TEST_TMPDIR}/repos/repo-a")" -eq 1 ]
}

@test "fetch excludes but does not initialise or remove a dangling .codegraph symlink" {
    make_bare_remote_and_clone repo-a
    ln -s "${BATS_TEST_TMPDIR}/missing-index" "${BATS_TEST_TMPDIR}/repos/repo-a/.codegraph"
    setup_fake_codegraph
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"Initialising codegraph"* ]]
    refute_fake_called '^codegraph'
    [ -L "${BATS_TEST_TMPDIR}/repos/repo-a/.codegraph" ]
    [ "$(codegraph_exclude_count "${BATS_TEST_TMPDIR}/repos/repo-a")" -eq 1 ]
    [ -z "$(git -C "${BATS_TEST_TMPDIR}/repos/repo-a" status --porcelain)" ]
}

@test "fetch excludes but does not initialise a .codegraph symlink to an index directory" {
    local _repo="${BATS_TEST_TMPDIR}/repos/repo-a"
    make_bare_remote_and_clone repo-a
    mkdir "${BATS_TEST_TMPDIR}/shared-index"
    : > "${BATS_TEST_TMPDIR}/shared-index/codegraph.db"
    ln -s "${BATS_TEST_TMPDIR}/shared-index" "${_repo}/.codegraph"
    setup_fake_codegraph
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
    refute_fake_called '^codegraph'
    [ -L "${_repo}/.codegraph" ]
    [ "$(codegraph_exclude_count "${_repo}")" -eq 1 ]
    [ -z "$(git -C "${_repo}" status --porcelain)" ]
}

@test "fetch does not list a pre-existing .codegraph index in info/exclude twice over two runs" {
    make_bare_remote_and_clone repo-a
    mkdir "${BATS_TEST_TMPDIR}/repos/repo-a/.codegraph"
    setup_fake_codegraph
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
    refute_fake_called '^codegraph'
    [ "$(codegraph_exclude_count "${BATS_TEST_TMPDIR}/repos/repo-a")" -eq 1 ]
}

@test "fetch skips a repo whose pre-existing .codegraph index cannot be excluded" {
    make_bare_remote_and_clone repo-a
    mkdir "${BATS_TEST_TMPDIR}/repos/repo-a/.codegraph"
    setup_fake_codegraph
    fail_git_for "rev-parse --path-format=absolute --git-path info/exclude"
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    assert_skipped_repo_a "could not exclude codegraph index"
    [[ "${output}" == *"Could not exclude the codegraph index for ${BATS_TEST_TMPDIR}/repos/repo-a"* ]]
    refute_fake_called '^codegraph'
}

@test "fetch rebases a clean repo with a pre-existing un-excluded .codegraph index on the first run" {
    local _repo="${BATS_TEST_TMPDIR}/repos/repo-a"
    local _pusher="${BATS_TEST_TMPDIR}/pusher"
    make_bare_remote_and_clone repo-a
    mkdir "${_repo}/.codegraph"
    : > "${_repo}/.codegraph/codegraph.db"
    [[ "$(git -C "${_repo}" status --porcelain)" == *"?? .codegraph/"* ]]
    git clone --quiet "${BATS_TEST_TMPDIR}/remotes/repo-a.git" "${_pusher}"
    git -C "${_pusher}" commit --quiet --allow-empty -m "upstream"
    git -C "${_pusher}" push --quiet
    setup_fake_codegraph
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"Pending changes"* ]]
    [[ "${output}" == *"No pending changes in working folder. Rebasing..."* ]]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
    [ "$(git -C "${_repo}" rev-parse HEAD)" = "$(git -C "${_pusher}" rev-parse HEAD)" ]
    refute_fake_called '^codegraph'
    [ "$(codegraph_exclude_count "${_repo}")" -eq 1 ]
}

@test "fetch skips a repo whose codegraph init fails" {
    make_bare_remote_and_clone repo-a
    setup_fake_codegraph
    cd "${BATS_TEST_TMPDIR}/repos"
    FAKE_EXIT_codegraph=1 run "${GIT_DIR_SCRIPTS}/fetch"
    assert_skipped_repo_a "could not initialise codegraph"
    [[ "${output}" == *"Could not initialise codegraph for ${BATS_TEST_TMPDIR}/repos/repo-a"* ]]
    assert_fake_called '^codegraph init '
    [ "$(codegraph_exclude_count "${BATS_TEST_TMPDIR}/repos/repo-a")" -eq 1 ]
}

@test "fetch removes the .codegraph a failed init left behind and initialises again on the next run" {
    make_bare_remote_and_clone repo-a
    replace_fake codegraph <<'EOF'
#!/bin/sh
printf 'codegraph %s (in %s)\n' "$*" "$(pwd)" >> "${FAKE_BIN_LOG}"
mkdir -p .codegraph
: > .codegraph/partial
exit 1
EOF
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    assert_skipped_repo_a "could not initialise codegraph"
    [ ! -e "${BATS_TEST_TMPDIR}/repos/repo-a/.codegraph" ]
    run "${GIT_DIR_SCRIPTS}/fetch"
    assert_skipped_repo_a "could not initialise codegraph"
    [ "$(grep -cxF "codegraph init (in ${BATS_TEST_TMPDIR}/repos/repo-a)" "${FAKE_BIN_LOG}")" -eq 2 ]
    [ ! -e "${BATS_TEST_TMPDIR}/repos/repo-a/.codegraph" ]
}

@test "fetch removes the .codegraph an init stopped by SIGTERM left behind, and its repo list" {
    make_bare_remote_and_clone repo-a
    local _tmp="${BATS_TEST_TMPDIR}/tmp"
    mkdir -p "${_tmp}"
    # A codegraph that sends fetch SIGTERM part way through init, as a Ctrl-C
    # during a slow init would. Init runs in a subshell, which the shell may or
    # may not fork: dash runs codegraph straight from fetch, but bash (/bin/sh
    # on Arch) forks a subshell that keeps fetch's command line, and signalling
    # that would only fail the init. So the whole parent chain is walked and
    # the outermost process running the fetch script is the one signalled.
    replace_fake codegraph <<'EOF'
#!/bin/sh
printf 'codegraph %s (in %s)\n' "$*" "$(pwd)" >> "${FAKE_BIN_LOG}"
mkdir -p .codegraph
: > .codegraph/partial
_fetch_pid=""
_pid=${PPID}
while [ "${_pid}" -gt 1 ]; do
    case "$(tr '\0' ' ' < "/proc/${_pid}/cmdline")" in
        *"/git/fetch"*)
            _fetch_pid=${_pid}
            ;;
    esac
    _pid=$(awk '/^PPid:/ { print $2 }' "/proc/${_pid}/status")
done
[ -n "${_fetch_pid}" ] && kill -TERM "${_fetch_pid}"
exit 143
EOF
    cd "${BATS_TEST_TMPDIR}/repos"

    TMPDIR="${_tmp}" run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -ne 0 ]
    [[ "${output}" != *"repo(s) fetched"* ]]
    assert_fake_called '^codegraph init '
    [ ! -e "${BATS_TEST_TMPDIR}/repos/repo-a/.codegraph" ]
    [ -z "$(ls -A "${_tmp}")" ]
}

@test "fetch does not initialise codegraph when codegraph is not installed" {
    make_bare_remote_and_clone repo-a
    [ -z "$(command -v codegraph)" ]
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"Initialising codegraph"* ]]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
    [ ! -e "${BATS_TEST_TMPDIR}/repos/repo-a/.codegraph" ]
    [ "$(codegraph_exclude_count "${BATS_TEST_TMPDIR}/repos/repo-a")" -eq 0 ]
}

@test "fetch excludes a pre-existing .codegraph index and rebases when codegraph is not installed" {
    local _repo="${BATS_TEST_TMPDIR}/repos/repo-a"
    local _pusher="${BATS_TEST_TMPDIR}/pusher"
    make_bare_remote_and_clone repo-a
    mkdir "${_repo}/.codegraph"
    : > "${_repo}/.codegraph/codegraph.db"
    git clone --quiet "${BATS_TEST_TMPDIR}/remotes/repo-a.git" "${_pusher}"
    git -C "${_pusher}" commit --quiet --allow-empty -m "upstream"
    git -C "${_pusher}" push --quiet
    [ -z "$(command -v codegraph)" ]
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/fetch"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"Initialising codegraph"* ]]
    [[ "${output}" != *"Pending changes"* ]]
    [[ "${output}" == *"No pending changes in working folder. Rebasing..."* ]]
    [[ "${output}" == *"1 repo(s) fetched, 0 repo(s) skipped"* ]]
    [ "$(git -C "${_repo}" rev-parse HEAD)" = "$(git -C "${_pusher}" rev-parse HEAD)" ]
    [ -f "${_repo}/.codegraph/codegraph.db" ]
    [ "$(codegraph_exclude_count "${_repo}")" -eq 1 ]
    [ -z "$(git -C "${_repo}" status --porcelain)" ]
}

@test "the suite keeps git on PATH when codegraph is installed in the same directory as git" {
    local _bin="${BATS_TEST_TMPDIR}/shared-bin"
    mkdir -p "${_bin}"
    ln -s "$(dirname "$(command -v git)")"/* "${_bin}/"
    rm -f "${_bin}/codegraph"
    printf '#!/bin/sh\nexit 0\n' > "${_bin}/codegraph"
    chmod +x "${_bin}/codegraph"
    prepend_to_path "${_bin}"
    hash -r
    remove_codegraph_from_path
    [ -z "$(command -v codegraph)" ]
    [[ "$(command -v git)" == "${BATS_TEST_TMPDIR}/path-without-codegraph."*/git ]]
    git --version
}

# ── optimise-git ─────────────────────────────────────────────────────────────

@test "optimise-git prunes, repacks, and garbage-collects every repo found" {
    make_bare_remote_and_clone repo-a
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/optimise-git"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Optimising"*"repo-a"* ]]
    [[ "${output}" == *"Done with"*"repo-a"* ]]
}

# Puts a git on PATH that fails whenever its arguments match the case pattern,
# every other call passing through to the real git.
# Usage: setup_failing_git <case-pattern>
setup_failing_git() {
    mkdir -p "${BATS_TEST_TMPDIR}/failing-git-bin"
    cat > "${BATS_TEST_TMPDIR}/failing-git-bin/git" <<EOF
#!/bin/sh
case "\$*" in
    $1) exit 1 ;;
esac
exec "$(command -v git)" "\$@"
EOF
    chmod +x "${BATS_TEST_TMPDIR}/failing-git-bin/git"
}

@test "optimise-git warns about a repo whose repack fails, goes on to the next, and exits non-zero" {
    make_bare_remote_and_clone repo-a
    make_bare_remote_and_clone repo-b
    cd "${BATS_TEST_TMPDIR}/repos"
    setup_failing_git '*"/repo-a repack"*'
    PATH="${BATS_TEST_TMPDIR}/failing-git-bin:${PATH}" run "${GIT_DIR_SCRIPTS}/optimise-git"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to repack"*"repo-a"* ]]
    [[ "${output}" != *"Done with ${BATS_TEST_TMPDIR}/repos/repo-a"* ]]
    [[ "${output}" == *"Done with ${BATS_TEST_TMPDIR}/repos/repo-b"* ]]
    [[ "${output}" == *"Not optimised: ${BATS_TEST_TMPDIR}/repos/repo-a"* ]]
    [[ "${output}" != *"Not optimised:"*"repo-b"* ]]
    [[ "${output}" == *"One or more repositories could not be optimised"* ]]
}

@test "optimise-git warns about a repo whose remotes cannot be listed and skips its later steps" {
    make_bare_remote_and_clone repo-a
    make_bare_remote_and_clone repo-b
    cd "${BATS_TEST_TMPDIR}/repos"
    setup_failing_git '*"/repo-b remote"'
    PATH="${BATS_TEST_TMPDIR}/failing-git-bin:${PATH}" run "${GIT_DIR_SCRIPTS}/optimise-git"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Done with ${BATS_TEST_TMPDIR}/repos/repo-a"* ]]
    [[ "${output}" == *"Failed to list the remotes of ${BATS_TEST_TMPDIR}/repos/repo-b"* ]]
    [[ "${output}" != *"Failed to list the remotes of"*"Repacking..."* ]]
    [[ "${output}" != *"Done with ${BATS_TEST_TMPDIR}/repos/repo-b"* ]]
    [[ "${output}" == *"Not optimised: ${BATS_TEST_TMPDIR}/repos/repo-b"* ]]
}

# ── clean ──────────────────────────────────────────────────────────────────

@test "clean dies on an unrecognised argument" {
    run "${GIT_DIR_SCRIPTS}/clean" --bogus
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Unknown argument: --bogus"* ]]
}

@test "clean removes ignored files and directories from every repo found, keeping untracked files that are not ignored" {
    local _repo
    for _repo in repo-a repo-b; do
        make_bare_remote_and_clone "${_repo}"
        printf 'bin/\n*.log\n' > "${BATS_TEST_TMPDIR}/repos/${_repo}/.gitignore"
        mkdir -p "${BATS_TEST_TMPDIR}/repos/${_repo}/bin/Release"
        printf 'x\n' > "${BATS_TEST_TMPDIR}/repos/${_repo}/bin/Release/app.dll"
        printf 'x\n' > "${BATS_TEST_TMPDIR}/repos/${_repo}/build.log"
        printf 'x\n' > "${BATS_TEST_TMPDIR}/repos/${_repo}/notes.txt"
    done
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/clean"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"2 repo(s) cleaned"* ]]
    for _repo in repo-a repo-b; do
        [ ! -e "${BATS_TEST_TMPDIR}/repos/${_repo}/bin" ]
        [ ! -e "${BATS_TEST_TMPDIR}/repos/${_repo}/build.log" ]
        [ -f "${BATS_TEST_TMPDIR}/repos/${_repo}/notes.txt" ]
        [ -f "${BATS_TEST_TMPDIR}/repos/${_repo}/.gitignore" ]
    done
}

@test "clean leaves repos under a .cache directory alone" {
    make_bare_remote_and_clone .cache/repo-a
    printf '*.log\n' > "${BATS_TEST_TMPDIR}/repos/.cache/repo-a/.gitignore"
    printf 'x\n' > "${BATS_TEST_TMPDIR}/repos/.cache/repo-a/build.log"
    make_bare_remote_and_clone repo-b
    cd "${BATS_TEST_TMPDIR}/repos"
    run "${GIT_DIR_SCRIPTS}/clean"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"1 repo(s) cleaned"* ]]
    [ -f "${BATS_TEST_TMPDIR}/repos/.cache/repo-a/build.log" ]
}

@test "clean warns about a repo it cannot clean, goes on to the next, and exits non-zero" {
    make_bare_remote_and_clone repo-a
    make_bare_remote_and_clone repo-b
    setup_failing_git "*/repo-a\\ clean*"
    cd "${BATS_TEST_TMPDIR}/repos"
    PATH="${BATS_TEST_TMPDIR}/failing-git-bin:${PATH}" run "${GIT_DIR_SCRIPTS}/clean"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Not cleaned: ${BATS_TEST_TMPDIR}/repos/repo-a"* ]]
    [[ "${output}" == *"Done with"*"repo-b"* ]]
    [[ "${output}" == *"One or more repositories could not be cleaned"* ]]
}

# ── rebase ───────────────────────────────────────────────────────────────────

@test "rebase fetches, rebases onto origin/main, then pushes with --force-with-lease" {
    setup_fake_bin git
    run "${GIT_DIR_SCRIPTS}/rebase"
    [ "${status}" -eq 0 ]
    assert_fake_called '^git fetch'
    assert_fake_called '^git rebase origin/main'
    assert_fake_called '^git push --force-with-lease$'
}

@test "rebase stops after a failed fetch and does not rebase or push" {
    setup_fake_bin git
    FAKE_EXIT_git=1
    export FAKE_EXIT_git
    run "${GIT_DIR_SCRIPTS}/rebase"
    [ "${status}" -ne 0 ]
    refute_fake_called '^git push'
}

# ── init-preview / update-preview / update-dotnet-sdk ───────────────────────

@test "init-preview dies when DOTNET_PREVIEW_VERSION is not set" {
    unset DOTNET_PREVIEW_VERSION
    run "${GIT_DIR_SCRIPTS}/init-preview"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"DOTNET_PREVIEW_VERSION not defined"* ]]
}

@test "init-preview creates the depends/sdk/dotnet/<version>/preview branch" {
    setup_fake_bin git update-dotnet-sdk
    # env (not `export` + a separate `run`) so shellcheck doesn't flag a
    # false-positive SC2030/SC2031 cross-@test-block scope warning - each
    # @test body is a genuinely independent bats invocation at runtime.
    run env DOTNET_PREVIEW_VERSION=11 "${GIT_DIR_SCRIPTS}/init-preview"
    [ "${status}" -eq 0 ]
    assert_fake_called '^git checkout -b depends/sdk/dotnet/11/preview'
    assert_fake_called '^update-dotnet-sdk'
    [[ "${output}" == *"Branch depends/sdk/dotnet/11/preview initialised"* ]]
}

@test "update-preview dies when DOTNET_PREVIEW_VERSION is not set" {
    unset DOTNET_PREVIEW_VERSION
    run "${GIT_DIR_SCRIPTS}/update-preview"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"DOTNET_PREVIEW_VERSION not defined"* ]]
}

@test "update-preview checks out the preview branch, rebases, and updates the sdk" {
    setup_fake_bin git rebase update-dotnet-sdk
    run env DOTNET_PREVIEW_VERSION=11 "${GIT_DIR_SCRIPTS}/update-preview"
    [ "${status}" -eq 0 ]
    assert_fake_called '^git checkout depends/sdk/dotnet/11/preview'
    assert_fake_called '^rebase'
    assert_fake_called '^update-dotnet-sdk'
}

@test "update-dotnet-sdk dies when DOTNET_PREVIEW_VERSION is not set" {
    unset DOTNET_PREVIEW_VERSION
    run "${GIT_DIR_SCRIPTS}/update-dotnet-sdk"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"DOTNET_PREVIEW_VERSION not defined"* ]]
}

@test "update-dotnet-sdk dies when no global.json is found" {
    cd "${BATS_TEST_TMPDIR}" || exit
    run env DOTNET_PREVIEW_VERSION=11 "${GIT_DIR_SCRIPTS}/update-dotnet-sdk"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not find"* ]]
}

@test "update-dotnet-sdk updates global.json to the latest GA release and commits it" {
    run_update_dotnet_sdk $'11.0.1\n11.0.2\n11.0.3-preview.1'
    assert_global_json_updated_and_committed 11.0.2 false
}

@test "update-dotnet-sdk updates global.json to the latest preview release when there is no GA release and commits it" {
    run_update_dotnet_sdk $'11.0.3-preview.1\n11.0.3-preview.2'
    assert_global_json_updated_and_committed 11.0.3-preview.2 true
}

@test "update-dotnet-sdk fails, naming the file and keeping the original, when global.json cannot be replaced with a GA release" {
    FAKE_EXIT_mv=1 run_update_dotnet_sdk 11.0.2 mv
    assert_global_json_kept "Could not replace ${BATS_TEST_TMPDIR}/repo/global.json"
}

@test "update-dotnet-sdk fails, naming the file and keeping the original, when global.json cannot be replaced with a preview release" {
    FAKE_EXIT_mv=1 run_update_dotnet_sdk 11.0.3-preview.1 mv
    assert_global_json_kept "Could not replace ${BATS_TEST_TMPDIR}/repo/global.json"
}

@test "update-dotnet-sdk fails, keeping the original global.json and committing nothing, when jq fails" {
    FAKE_EXIT_jq=1 run_update_dotnet_sdk 11.0.2 jq
    assert_global_json_kept "Could not update the SDK version in ${BATS_TEST_TMPDIR}/repo/global.json"
}

@test "update-dotnet-sdk fails, keeping the original global.json and committing nothing, when jq writes nothing" {
    run_update_dotnet_sdk 11.0.3-preview.1 jq
    assert_global_json_kept "Updating the SDK version in ${BATS_TEST_TMPDIR}/repo/global.json produced no output"
}
