#!/usr/bin/env bats
# Tests for the environment test_helper gives the code under test. Loading it
# clears the variables that name a git repository, so a suite started from a
# git hook works on its own scratch repositories, and points git at no global
# and no system config, so no suite reads the git settings of whoever runs it
# or of the machine. It also clears the caller's git identity, trace and
# template settings, BASH_ENV and XDG_CONFIG_HOME, and sets the C locale.
# Its run_with_clean_tool_env
# is what every suite that sources a bash.bashrc.d section relies on to keep
# the settings of whoever runs the suite out of the result and what the code
# creates out of their home.

bats_require_minimum_version 1.5.0

load test_helper

setup() {
    export HOME="${BATS_TEST_TMPDIR}/home"
    mkdir -p "${HOME}"
}

# Creates a repository with one commit whose git directory sits apart from
# its working tree, which is what makes git export GIT_DIR to the hooks it
# runs there. Sets DECOY_GIT_DIR.
setup_decoy_repository() {
    DECOY_GIT_DIR="${BATS_TEST_TMPDIR}/decoy.git"
    git init --quiet --separate-git-dir "${DECOY_GIT_DIR}" "${BATS_TEST_TMPDIR}/decoy"
    git -C "${BATS_TEST_TMPDIR}/decoy" -c user.name=Decoy -c user.email=decoy@example.com \
        commit --quiet --allow-empty -m "decoy"
}

# Prints the decoy's config, every ref with the commit it points at, and
# what its index holds.
decoy_state() {
    cat "${DECOY_GIT_DIR}/config"
    git --git-dir="${DECOY_GIT_DIR}" show-ref --head
    git --git-dir="${DECOY_GIT_DIR}" ls-files --stage
}

GIT_USING_TEST_NAME="git works on the scratch repositories"

# Writes a suite that loads test_helper and then uses git the way the real
# suites do: a bare and a plain scratch repository, an identity, a commit and
# a staged file. Prints its path.
#
# The line that declares the suite's test is printed rather than written out
# in the heredoc: bats finds tests by matching each line of a file, heredocs
# included, so a line here that began with the test keyword would be taken
# for a test of this file and rewritten before the heredoc was ever read.
write_git_using_suite() {
    local _suite="${BATS_TEST_TMPDIR}/git-using.bats"
    {
        printf 'load "%s/test/test_helper"\n\n' "${REPO_DIR}"
        printf '%s "%s" {\n' '@test' "${GIT_USING_TEST_NAME}"
        cat <<'EOF'
    cd "${BATS_TEST_TMPDIR}"
    git init --quiet --bare origin.git
    git init --quiet repo
    git -C repo config user.email "test@example.com"
    git -C repo config user.name "Test"
    git -C repo commit --quiet --allow-empty -m "initial"
    : > repo/Changed.cs
    git -C repo add Changed.cs

    [ "$(git -C origin.git rev-parse --is-bare-repository)" = true ]
    [ "$(git -C repo rev-parse --absolute-git-dir)" = "$(readlink -f repo/.git)" ]
    [ "$(git -C repo config --local user.name)" = Test ]
    [ "$(git -C repo log --format=%s)" = initial ]
    [ "$(git -C repo ls-files)" = Changed.cs ]
}
EOF
    } > "${_suite}"
    printf '%s\n' "${_suite}"
}

# Succeeds when load_test_helper_afresh ran the load to its end and left no
# GIT_ variable set but the two test_helper sets itself.
assert_loaded_with_only_the_config_isolation_set() {
    [ "${lines[0]}" = loaded ] || return 1
    [ "${#lines[@]}" -eq 3 ] || return 1
    grep -qx GIT_CONFIG_GLOBAL <<< "${output}" || return 1
    grep -qx GIT_CONFIG_SYSTEM <<< "${output}"
}

@test "a suite started from a git hook leaves the hook's repository untouched and works on its own scratch repositories" {
    local _suite _before
    setup_decoy_repository
    _suite="$(write_git_using_suite)"
    _before="$(decoy_state)"

    # What git exports to a pre-commit hook of a repository like the decoy.
    run env GIT_DIR="${DECOY_GIT_DIR}" GIT_INDEX_FILE="${DECOY_GIT_DIR}/index" GIT_PREFIX= bats "${_suite}"
    [ "$(decoy_state)" = "${_before}" ]
    [ "${status}" -eq 0 ]
    # A suite bats found no test in passes as well, having run no git at all.
    [ "${lines[0]}" = "1..1" ]
    [ "${lines[1]}" = "ok 1 ${GIT_USING_TEST_NAME}" ]
}

@test "loading test_helper clears every variable git lists as naming a repository" {
    local _elsewhere="${BATS_TEST_TMPDIR}/elsewhere" _var
    local -a _named=()
    while IFS= read -r _var; do
        _named+=("${_var}=${_elsewhere}")
    done < <(git rev-parse --local-env-vars)
    [ "${#_named[@]}" -gt 0 ]

    # shellcheck disable=SC2016 # expanded by the bash that env starts
    run env "${_named[@]}" bash -c '. "$1" && env' _ "${REPO_DIR}/test/test_helper.bash"
    [ "${status}" -eq 0 ]
    run ! grep -F "${_elsewhere}" <<< "${output}"
}

@test "every variable git lists as naming a repository starts with GIT_" {
    # test_helper asks git for the list only when a GIT_ variable is set, so
    # a listed name without the prefix would be one it could leave in place.
    run git rev-parse --local-env-vars
    [ "${status}" -eq 0 ]
    [ "${#lines[@]}" -gt 0 ]
    run ! grep -v '^GIT_' <<< "${output}"
}

# Runs the given script in a bash of its own that has loaded test_helper
# first, with the path of test_helper as $1. That bash starts with no GIT_
# variable but the ones given, whatever the load of this file, setup and
# whoever runs the suite have set.
# Usage: run_after_loading_test_helper_afresh <script> [<VAR=value> ...]
run_after_loading_test_helper_afresh() {
    local _script="$1" _var
    local -a _env=()
    shift
    for _var in "${!GIT_@}"; do
        _env+=(-u "${_var}")
    done
    run --separate-stderr env "${_env[@]}" "$@" bash -c ". \"\$1\"; ${_script}" _ "${REPO_DIR}/test/test_helper.bash"
}

# Loads test_helper in such a bash, which prints "loaded" only when the load
# ran to its end, then the name of each GIT_ variable still set, one a line.
# Usage: load_test_helper_afresh [<GIT_VAR=value> ...]
load_test_helper_afresh() {
    # shellcheck disable=SC2016 # expanded by the bash that env starts
    run_after_loading_test_helper_afresh 'printf "%s\n" loaded ${!GIT_@}' "$@"
}

# Writes a git config file holding the setting decoy.<name> = seen at the
# given path, for a test to find out whether git reads that file.
# Usage: write_decoy_git_config <path> <name>
write_decoy_git_config() {
    mkdir -p "${1%/*}"
    printf '[decoy]\n\t%s = seen\n' "$2" > "$1"
}

# Prints every decoy setting the git config in force holds, as git sees it
# from a directory that is in no repository.
# shellcheck disable=SC2016 # expanded by the bash that runs it
DECOY_SETTINGS_SEEN='git -C "${BATS_TEST_TMPDIR}" config --get-regexp "^decoy\\."'

@test "loading test_helper stops when git fails to list its repository variables" {
    setup_fake_bin git
    export FAKE_EXIT_git=1
    load_test_helper_afresh GIT_INDEX_FILE="${BATS_TEST_TMPDIR}/index"
    [ "${status}" -eq 1 ]
    [ -z "${output}" ]
    [[ "${stderr}" == *"git did not list its repository variables"* ]]
}

@test "loading test_helper stops when git lists no repository variables" {
    setup_fake_bin git
    load_test_helper_afresh GIT_INDEX_FILE="${BATS_TEST_TMPDIR}/index"
    [ "${status}" -eq 1 ]
    [ -z "${output}" ]
    [[ "${stderr}" == *"git did not list its repository variables"* ]]
}

@test "loading test_helper asks git for the list when the only GIT_ variable set is one git does not list" {
    # GIT_EDITOR is what git gives a pre-commit hook when the commit opens no
    # editor. Nothing tells it apart from a listed variable but the list.
    setup_fake_bin git
    load_test_helper_afresh GIT_EDITOR=:
    [ "${status}" -eq 1 ]
    assert_fake_called '^git rev-parse --local-env-vars$'
}

@test "loading test_helper asks git for the list and clears a listed variable that is set but empty" {
    # A variable git lists counts as set with no value: it is the name being
    # set that sends the load to git, not what the variable holds.
    setup_fake_bin git
    seed_fake_output git <<< "GIT_INDEX_FILE"
    load_test_helper_afresh GIT_INDEX_FILE=
    [ "${status}" -eq 0 ]
    assert_fake_called '^git rev-parse --local-env-vars$'
    # The variable is no longer set.
    assert_loaded_with_only_the_config_isolation_set
}

@test "loading test_helper does not start git when no GIT_ variable is set" {
    # The fake lists nothing, so the load would stop if git were asked.
    setup_fake_bin git
    load_test_helper_afresh
    [ "${status}" -eq 0 ]
    assert_loaded_with_only_the_config_isolation_set
    [ -z "${stderr}" ]
    [ ! -s "${FAKE_BIN_LOG}" ]
}

@test "loading test_helper does not start git when the only GIT_ variables set are the two it sets itself" {
    # What every load after the first inherits: bats loads test_helper for
    # the file and again in the process of each test. The fake lists nothing,
    # so the load would stop if git were asked.
    setup_fake_bin git
    load_test_helper_afresh GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
    [ "${status}" -eq 0 ]
    assert_loaded_with_only_the_config_isolation_set
    [ -z "${stderr}" ]
    [ ! -s "${FAKE_BIN_LOG}" ]
}

@test "loading test_helper still asks git for the list when a repository or config variable is set beside the two it sets itself" {
    # GIT_CONFIG, GIT_CONFIG_COUNT and GIT_CONFIG_PARAMETERS begin as the
    # helper's own names do, and GIT_CONFIG_GLOBAL_ and GIT_CONFIG_NOSYSTEM
    # are near them without being listed: none may pass for one of the two.
    local _var
    setup_fake_bin git
    for _var in GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_CONFIG GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_CONFIG_GLOBAL_ GIT_CONFIG_NOSYSTEM; do
        : > "${FAKE_BIN_LOG}"
        load_test_helper_afresh GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null "${_var}=${BATS_TEST_TMPDIR}/elsewhere"
        [ "${status}" -eq 1 ]
        [ -z "${output}" ]
        [[ "${stderr}" == *"git did not list its repository variables"* ]]
        assert_fake_called '^git rev-parse --local-env-vars$'
    done
}

@test "git lists neither of the variables test_helper sets itself as naming a repository" {
    # test_helper does not ask git for the list when these are the only GIT_
    # variables set, so one that git listed would be one it left in place.
    run git rev-parse --local-env-vars
    [ "${status}" -eq 0 ]
    [ "${#lines[@]}" -gt 0 ]
    run ! grep -x -e GIT_CONFIG_GLOBAL -e GIT_CONFIG_SYSTEM <<< "${output}"
}

@test "git reads no global config after test_helper loads, in HOME or under XDG_CONFIG_HOME" {
    # Stand in for the ~/.gitconfig and ~/.config/git/config of whoever runs
    # the suite. This file loaded test_helper before the test started.
    local _xdg="${BATS_TEST_TMPDIR}/xdg"
    write_decoy_git_config "${HOME}/.gitconfig" home
    write_decoy_git_config "${_xdg}/git/config" xdg
    local -x XDG_CONFIG_HOME="${_xdg}"

    # Precondition: git reads both when it is not told where its config is.
    run env -u GIT_CONFIG_GLOBAL git -C "${BATS_TEST_TMPDIR}" config --get-regexp '^decoy\.'
    [ "${status}" -eq 0 ]
    [ "${output}" = "decoy.xdg seen
decoy.home seen" ]

    run git -C "${BATS_TEST_TMPDIR}" config --get-regexp '^decoy\.'
    [ "${status}" -eq 1 ]
    [ -z "${output}" ]
}

@test "git finds an empty global and an empty system config after test_helper loads" {
    # The machine's /etc/gitconfig cannot be stood in for, so this asks git
    # for all it holds at each scope. Left to itself git prints the settings
    # of whoever runs the suite and of the machine, and fails where there is
    # no such file, as there is no ~/.gitconfig in the test's HOME.
    local _scope
    for _scope in --global --system; do
        run --separate-stderr git config "${_scope}" --list
        [ "${status}" -eq 0 ]
        [ -z "${output}" ]
        [ -z "${stderr}" ]
    done
    [ "${GIT_CONFIG_GLOBAL}" = /dev/null ]
    [ "${GIT_CONFIG_SYSTEM}" = /dev/null ]
}

@test "loading test_helper replaces a global and a system config the caller points git at" {
    local _global="${BATS_TEST_TMPDIR}/callers/gitconfig" _system="${BATS_TEST_TMPDIR}/callers/etc-gitconfig"
    write_decoy_git_config "${_global}" global
    write_decoy_git_config "${_system}" system

    # Precondition: git reads both where the caller points it.
    run env GIT_CONFIG_GLOBAL="${_global}" GIT_CONFIG_SYSTEM="${_system}" git -C "${BATS_TEST_TMPDIR}" config --get-regexp '^decoy\.'
    [ "${status}" -eq 0 ]
    [ "${output}" = "decoy.system seen
decoy.global seen" ]

    run_after_loading_test_helper_afresh "${DECOY_SETTINGS_SEEN}" GIT_CONFIG_GLOBAL="${_global}" GIT_CONFIG_SYSTEM="${_system}"
    [ "${status}" -eq 1 ]
    [ -z "${output}" ]
    [ -z "${stderr}" ]
}

@test "loading test_helper clears the config a caller gives git through the environment" {
    local -a _given=(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=decoy.counted GIT_CONFIG_VALUE_0=seen "GIT_CONFIG_PARAMETERS='decoy.parameter=seen'")

    # Precondition: git takes both settings from the environment.
    run env "${_given[@]}" git -C "${BATS_TEST_TMPDIR}" config --get-regexp '^decoy\.'
    [ "${status}" -eq 0 ]
    [ "${output}" = "decoy.counted seen
decoy.parameter seen" ]

    run_after_loading_test_helper_afresh "${DECOY_SETTINGS_SEEN}" "${_given[@]}"
    [ "${status}" -eq 1 ]
    [ -z "${output}" ]
    [ -z "${stderr}" ]
}

@test "loading test_helper clears a caller's GIT_CONFIG_NOSYSTEM, so git reads the system config a test points it at" {
    local _system="${BATS_TEST_TMPDIR}/tests/etc-gitconfig"
    write_decoy_git_config "${_system}" system

    # Precondition: left to itself, git skips the file a test names.
    run env GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_SYSTEM="${_system}" git -C "${BATS_TEST_TMPDIR}" config --get-regexp '^decoy\.'
    [ "${status}" -eq 1 ]
    [ -z "${output}" ]

    # shellcheck disable=SC2016 # expanded by the bash that loads test_helper
    run_after_loading_test_helper_afresh 'GIT_CONFIG_SYSTEM="${BATS_TEST_TMPDIR}/tests/etc-gitconfig" '"${DECOY_SETTINGS_SEEN}" GIT_CONFIG_NOSYSTEM=1
    [ "${status}" -eq 0 ]
    [ "${output}" = "decoy.system seen" ]
    [ -z "${stderr}" ]
}

@test "a script a test runs after test_helper loads inherits the config isolation" {
    # A script under test is a process of its own, as this one is, and the
    # git it runs must read no more than the git of the test does.
    local _script="${BATS_TEST_TMPDIR}/script-under-test"
    write_decoy_git_config "${HOME}/.gitconfig" home
    cat > "${_script}" <<'EOF'
#!/bin/sh
printf '%s\n' "global=${GIT_CONFIG_GLOBAL-unset}" "system=${GIT_CONFIG_SYSTEM-unset}"
git config --global --list
git config --system --list
EOF
    chmod +x "${_script}"

    run "${_script}"
    [ "${status}" -eq 0 ]
    [ "${output}" = "global=/dev/null
system=/dev/null" ]
}

@test "loading test_helper clears the caller's git identity, trace and template settings without starting git" {
    # The fake lists nothing, so the load would stop if git were asked.
    setup_fake_bin git
    load_test_helper_afresh GIT_AUTHOR_NAME=Caller GIT_AUTHOR_EMAIL=caller@example.com GIT_AUTHOR_DATE=bogus \
        GIT_COMMITTER_NAME=Caller GIT_COMMITTER_EMAIL=caller@example.com GIT_COMMITTER_DATE=bogus \
        GIT_TRACE=1 GIT_TRACE_PACKET=1 GIT_TEMPLATE_DIR="${BATS_TEST_TMPDIR}/templates" \
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
    [ "${status}" -eq 0 ]
    assert_loaded_with_only_the_config_isolation_set
    [ -z "${stderr}" ]
    [ ! -s "${FAKE_BIN_LOG}" ]
}

@test "a commit made after test_helper loads takes the repository's identity and runs none of the caller's template hooks" {
    local _templates="${BATS_TEST_TMPDIR}/callers-templates" _repo="${BATS_TEST_TMPDIR}/repo"
    mkdir -p "${_templates}/hooks"
    printf '#!/bin/sh\necho "caller hook ran" >&2\nexit 1\n' > "${_templates}/hooks/pre-commit"
    chmod +x "${_templates}/hooks/pre-commit"
    # Grouped as test_helper clears them: identity, then trace, then templates.
    local -a _caller=(GIT_AUTHOR_NAME=Caller GIT_AUTHOR_EMAIL=caller@example.com GIT_AUTHOR_DATE=bogus
        GIT_COMMITTER_NAME=Caller GIT_COMMITTER_EMAIL=caller@example.com GIT_COMMITTER_DATE=bogus
        GIT_TRACE=1 GIT_TEMPLATE_DIR="${_templates}")
    local _script
    printf -v _script 'git init --quiet %q && git -C %q -c user.name=Repo -c user.email=repo@example.com commit --quiet --allow-empty -m first && git -C %q log --format="%%an %%cn"' \
        "${_repo}" "${_repo}" "${_repo}"

    # Precondition: left to itself, git takes all of them from the caller.
    run --separate-stderr env "${_caller[@]}" bash -c "${_script}"
    [ "${status}" -ne 0 ]
    rm -rf "${_repo}"

    run_after_loading_test_helper_afresh "${_script}" "${_caller[@]}"
    [ "${status}" -eq 0 ]
    [ "${output}" = "Repo Repo" ]
    [ -z "${stderr}" ]
}

@test "loading test_helper gives the code under test the C locale whatever locale the caller has" {
    # Read from a process of its own, as a script under test is, so the
    # setting is seen to be exported. A caller with only LANG set starts it
    # with no LC_ALL at all.
    local _given
    for _given in LC_ALL=de_DE.UTF-8 "-u LC_ALL"; do
        # shellcheck disable=SC2086 # the -u form is two words on purpose
        run_after_loading_test_helper_afresh 'env' ${_given} LANG=de_DE.UTF-8
        [ "${status}" -eq 0 ]
        grep -qx 'LC_ALL=C' <<< "${output}"
    done
}

@test "loading test_helper clears a BASH_ENV the caller sets, so no script under test sources it" {
    local _sourced="${BATS_TEST_TMPDIR}/bash-env"
    printf 'echo "caller BASH_ENV sourced"\n' > "${_sourced}"

    # Precondition: a non-interactive bash sources it.
    run env BASH_ENV="${_sourced}" bash -c 'echo ran'
    [ "${output}" = "caller BASH_ENV sourced
ran" ]

    run_after_loading_test_helper_afresh 'bash -c "echo ran"' BASH_ENV="${_sourced}"
    [ "${status}" -eq 0 ]
    # Once, by the bash that loads test_helper, before the load could clear it.
    [ "${output}" = "caller BASH_ENV sourced
ran" ]
}

@test "git uses none of the caller's global ignore and attributes after test_helper loads" {
    local _xdg="${BATS_TEST_TMPDIR}/callers-config" _repo="${BATS_TEST_TMPDIR}/repo"
    mkdir -p "${_xdg}/git"
    printf '*.cs\n' > "${_xdg}/git/ignore"
    printf '*.cs diff=decoy\n' > "${_xdg}/git/attributes"
    git init --quiet "${_repo}"
    local _script
    printf -v _script 'git -C %q check-ignore -q x.cs; echo "ignored=$?"; git -C %q check-attr diff -- x.cs' "${_repo}" "${_repo}"

    # Precondition: git reads both from under the caller's XDG_CONFIG_HOME.
    run env XDG_CONFIG_HOME="${_xdg}" bash -c "${_script}"
    [ "${output}" = "ignored=0
x.cs: diff: decoy" ]

    run_after_loading_test_helper_afresh "${_script}" XDG_CONFIG_HOME="${_xdg}"
    [ "${status}" -eq 0 ]
    [ "${output}" = "ignored=1
x.cs: diff: unspecified" ]
}

@test "enter_dir_in_no_repository leaves git finding no repository above the test's directory" {
    git init --quiet "${BATS_TEST_TMPDIR}"
    mkdir -p "${BATS_TEST_TMPDIR}/work"

    # Precondition: git finds the repository the test's directory is in.
    run git -C "${BATS_TEST_TMPDIR}/work" rev-parse --show-toplevel
    [ "${status}" -eq 0 ]

    enter_dir_in_no_repository
    [ "${PWD}" = "${BATS_TEST_TMPDIR}/work" ]
    run git rev-parse --show-toplevel
    [ "${status}" -ne 0 ]
    # A script under test gets the ceiling as well.
    run bash -c 'git rev-parse --show-toplevel'
    [ "${status}" -ne 0 ]
}

@test "run_with_clean_tool_env clears the caller's tool settings and gives the command a minimal PATH" {
    NVM_DIR=/caller/nvm GOENV=/caller/go/env GOFLAGS=-caller GOPATH=/caller/go GOROOT=/caller/goroot GOTOOLCHAIN=caller BUN_INSTALL=/caller/bun DOTNET_NOLOGO=caller DOTNET_ROOT=/caller/dotnet LINUX_DISTRIBUTION=caller CREDFETO_TEST_ROOT=/caller/root \
        run run_with_clean_tool_env env
    [ "${status}" -eq 0 ]
    grep -qx 'PATH=/usr/bin:/bin' <<< "${output}"
    run ! grep -E '^(NVM_DIR|GOENV|GOFLAGS|GOPATH|GOROOT|GOTOOLCHAIN|BUN_INSTALL|DOTNET_NOLOGO|DOTNET_ROOT|LINUX_DISTRIBUTION|CREDFETO_TEST_ROOT)=' <<< "${output}"
}

@test "run_with_clean_tool_env points the XDG base directories at the test's HOME, whatever the caller has them set to" {
    XDG_CONFIG_HOME=/caller/config XDG_DATA_HOME=/caller/data XDG_STATE_HOME=/caller/state XDG_CACHE_HOME=/caller/cache \
        run run_with_clean_tool_env env
    [ "${status}" -eq 0 ]
    grep -qx "XDG_CONFIG_HOME=${HOME}/.config" <<< "${output}"
    grep -qx "XDG_DATA_HOME=${HOME}/.local/share" <<< "${output}"
    grep -qx "XDG_STATE_HOME=${HOME}/.local/state" <<< "${output}"
    grep -qx "XDG_CACHE_HOME=${HOME}/.cache" <<< "${output}"
    run ! grep -F '/caller/' <<< "${output}"
}

@test "run_with_clean_tool_env does the same when the caller has no XDG base directories set" {
    # env -u, not unset, so shellcheck does not flag a cross-@test
    # modification (SC2030/SC2031). The function is exported for the bash
    # that env starts.
    export -f run_with_clean_tool_env
    run env -u XDG_CONFIG_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME -u XDG_CACHE_HOME bash -c 'run_with_clean_tool_env env'
    [ "${status}" -eq 0 ]
    grep -qx "XDG_CONFIG_HOME=${HOME}/.config" <<< "${output}"
    grep -qx "XDG_CACHE_HOME=${HOME}/.cache" <<< "${output}"
}

@test "run_with_clean_tool_env applies a VAR=value argument after its own settings" {
    run run_with_clean_tool_env NVM_DIR=/chosen/nvm XDG_CONFIG_HOME=/chosen/config /usr/bin/env
    [ "${status}" -eq 0 ]
    grep -qx 'NVM_DIR=/chosen/nvm' <<< "${output}"
    grep -qx 'XDG_CONFIG_HOME=/chosen/config' <<< "${output}"
}

@test "run_with_clean_tool_env passes on a CREDFETO_TEST_ROOT given as a VAR=value argument" {
    CREDFETO_TEST_ROOT=/caller/root run run_with_clean_tool_env CREDFETO_TEST_ROOT=/chosen/root /usr/bin/env
    [ "${status}" -eq 0 ]
    grep -qx 'CREDFETO_TEST_ROOT=/chosen/root' <<< "${output}"
}

@test "run_with_clean_tool_env does not run the command when HOME is not the test's own" {
    local _marker="${BATS_TEST_TMPDIR}/ran"
    HOME=/nonexistent/real-home run --separate-stderr run_with_clean_tool_env touch "${_marker}"
    [ "${status}" -eq 1 ]
    [[ "${stderr}" == *"HOME (/nonexistent/real-home) is not under the test's temporary directory"* ]]
    [ ! -e "${_marker}" ]
}

@test "70_nvm.sh run through the clean environment sets nvm up under the test's HOME, not where the caller's XDG_CONFIG_HOME points" {
    local _package
    _package="$(setup_fake_nvm_package)"
    # Stands in for the real ~/.config of whoever runs the suite, which
    # 20_xdg-dirs.sh exports on every machine this repo installs.
    # shellcheck disable=SC2016
    XDG_CONFIG_HOME="${BATS_TEST_TMPDIR}/callers-config" run_section_shell CREDFETO_TEST_ROOT="$(stand_in_root)" non-interactive '. "$1/70_nvm.sh"; printf "%s\n" "${NVM_DIR}"'
    [ "${status}" -eq 0 ]
    [ "${output}" = "${HOME}/.config/nvm" ]
    [ "$(readlink "${HOME}/.config/nvm/nvm.sh")" = "${_package}/nvm.sh" ]
    [ ! -e "${BATS_TEST_TMPDIR}/callers-config" ]
}

# Prints how many times the directory the fakes live in is on PATH.
fake_bin_dir_path_entries() {
    tr ':' '\n' <<< "${PATH}" | grep -cxF -- "${FAKE_BIN_DIR}"
}

@test "replace_fake puts its fake on PATH without setup_fake_bin being called first" {
    replace_fake bats-replaced-tool <<'EOF'
#!/bin/sh
echo "replacement ran with $*"
EOF
    [ "$(command -v bats-replaced-tool)" = "${FAKE_BIN_DIR}/bats-replaced-tool" ]
    run bats-replaced-tool one two
    [ "${status}" -eq 0 ]
    [ "${output}" = "replacement ran with one two" ]
    [ "$(fake_bin_dir_path_entries)" -eq 1 ]
    # The log is there for the fake to write to, and for the assertions.
    [ -f "${FAKE_BIN_LOG}" ]
    refute_fake_called '.'
}

@test "the fake directory is on PATH once however the fake helpers are combined" {
    replace_fake bats-replaced-tool <<< '#!/bin/sh'
    replace_fake bats-replaced-tool <<< '#!/bin/sh'
    [ "$(fake_bin_dir_path_entries)" -eq 1 ]
    setup_fake_bin bats-stock-tool
    [ "$(fake_bin_dir_path_entries)" -eq 1 ]
    setup_fake_sudo
    [ "$(fake_bin_dir_path_entries)" -eq 1 ]
    replace_fake bats-stock-tool <<< '#!/bin/sh'
    [ "$(fake_bin_dir_path_entries)" -eq 1 ]
    [ "${PATH%%:*}" = "${FAKE_BIN_DIR}" ]
}

# Puts the given directory at the front of PATH, as a test would to bring in
# tools of its own after the fake helpers have run.
put_dir_ahead_on_path() {
    PATH="$1:${PATH}"
}

# Prints the PATH ensure_fake_bin_dir leaves when started from the given PATH.
# PATH is local to it, so the caller's PATH is back as it was once it returns.
# None of the PATHs the tests give finds mkdir, which the helper runs, so its
# path goes in the hash table, which bash empties on every PATH assignment.
path_after_ensure_fake_bin_dir() {
    local mkdir_path
    mkdir_path="$(command -v mkdir)"
    local PATH="$1"
    hash -p "${mkdir_path}" mkdir
    ensure_fake_bin_dir
    printf '%s\n' "${PATH}"
}

@test "replace_fake moves the fake directory back in front of a directory put ahead of it" {
    setup_fake_bin bats-stock-tool
    local decoy_dir="${BATS_TEST_TMPDIR}/decoy-bin"
    mkdir -p "${decoy_dir}"
    printf '#!/bin/sh\necho "decoy ran"\n' > "${decoy_dir}/bats-replaced-tool"
    chmod +x "${decoy_dir}/bats-replaced-tool"
    put_dir_ahead_on_path "${decoy_dir}"
    replace_fake bats-replaced-tool <<'EOF'
#!/bin/sh
echo "fake ran"
EOF
    [ "${PATH%%:*}" = "${FAKE_BIN_DIR}" ]
    [ "$(fake_bin_dir_path_entries)" -eq 1 ]
    run bats-replaced-tool
    [ "${output}" = "fake ran" ]
}

@test "ensure_fake_bin_dir puts the fake directory first exactly once wherever PATH holds it" {
    # Each case is a PATH to start from and the PATH that must follow. The
    # names that only start or end like the fake directory must stay put, and
    # so must every empty entry, which stands for the current directory.
    local fake="${BATS_TEST_TMPDIR}/fakebin"
    local -a cases=(
        "" "${fake}:"
        ":" "${fake}::"
        "/a:" "${fake}:/a:"
        ":/a" "${fake}::/a"
        "/a::/b" "${fake}:/a::/b"
        "${fake}:" "${fake}:"
        ":${fake}" "${fake}:"
        "${fake}::${fake}" "${fake}:"
        "${fake}" "${fake}"
        "${fake}:/a" "${fake}:/a"
        "/a:${fake}:/b" "${fake}:/a:/b"
        "/a:${fake}" "${fake}:/a"
        "${fake}:/a:${fake}:${fake}" "${fake}:/a"
        "${fake}x:/a:x${fake}" "${fake}:${fake}x:/a:x${fake}"
        "${fake}/sub:/a" "${fake}:${fake}/sub:/a"
    )
    local i result
    for ((i = 0; i < ${#cases[@]}; i += 2)); do
        result="$(path_after_ensure_fake_bin_dir "${cases[i]}")"
        [ "${result}" = "${cases[i + 1]}" ] || {
            printf 'from [%s] got [%s], wanted [%s]\n' "${cases[i]}" "${result}" "${cases[i + 1]}"
            return 1
        }
    done
}

@test "replace_fake replaces one fake setup_fake_bin made and leaves the others and the log alone" {
    setup_fake_bin bats-replaced-tool bats-stock-tool
    bats-stock-tool before
    replace_fake bats-replaced-tool <<'EOF'
#!/bin/sh
echo "replacement ran"
EOF
    run bats-replaced-tool
    [ "${output}" = "replacement ran" ]
    bats-stock-tool after
    [ "$(cat "${FAKE_BIN_LOG}")" = "bats-stock-tool before
bats-stock-tool after" ]
}

@test "a fake replace_fake writes from a quoted heredoc logs to the shared log without the test exporting anything" {
    # The fake is a process of its own, so it sees the log's path only if
    # the helper exported it. Without it the fake stops at its guard, so its
    # status, its stderr and what the log holds are the things to assert.
    replace_fake bats-replaced-tool <<'EOF'
#!/bin/sh
printf 'bats-replaced-tool %s\n' "$*" >> "${FAKE_BIN_LOG}"
EOF
    run --separate-stderr bats-replaced-tool one two
    [ "${status}" -eq 0 ]
    [ -z "${stderr}" ]
    [ "$(cat "${FAKE_BIN_LOG}")" = "bats-replaced-tool one two" ]
}

@test "the fakes setup_fake_bin and setup_fake_sudo write have no path of the test's written into them and still log and echo canned output" {
    setup_fake_sudo bats-stock-tool
    seed_fake_output bats-stock-tool <<< "canned"
    # Each reads where the log and the canned output are from its
    # environment, as a fake given to replace_fake does.
    run grep -rF -- "${BATS_TEST_TMPDIR}" "${FAKE_BIN_DIR}"
    [ "${status}" -eq 1 ]
    grep -qF ">> \"\${FAKE_BIN_LOG}\"" "${FAKE_BIN_DIR}/bats-stock-tool"
    grep -qF "\"\${FAKE_BIN_OUTPUT_DIR}/bats-stock-tool\"" "${FAKE_BIN_DIR}/bats-stock-tool"
    grep -qF ">> \"\${FAKE_BIN_LOG}\"" "${FAKE_BIN_DIR}/sudo"

    run --separate-stderr bats-stock-tool one two
    [ "${status}" -eq 0 ]
    [ "${output}" = "canned" ]
    [ -z "${stderr}" ]
    run --separate-stderr sudo three
    [ "${status}" -eq 0 ]
    [ -z "${stderr}" ]
    [ "$(cat "${FAKE_BIN_LOG}")" = "bats-stock-tool one two
sudo three" ]
}

@test "a fake started through run_with_clean_tool_env still logs and echoes its canned output" {
    # The suites run fakes this way, so it must leave the two variables the
    # fakes read in the environment.
    setup_fake_bin bats-stock-tool
    seed_fake_output bats-stock-tool <<< "canned"
    run --separate-stderr run_with_clean_tool_env PATH="${FAKE_BIN_DIR}:/usr/bin:/bin" bats-stock-tool one
    [ "${status}" -eq 0 ]
    [ "${output}" = "canned" ]
    [ -z "${stderr}" ]
    [ "$(cat "${FAKE_BIN_LOG}")" = "bats-stock-tool one" ]
}

@test "a fake setup_fake_bin writes fails, without logging or echoing its canned output, when FAKE_BIN_LOG is not set" {
    # Logging nowhere and exiting as asked would let every refute_fake_called
    # pass without looking at anything.
    setup_fake_bin bats-stock-tool
    seed_fake_output bats-stock-tool <<< "canned"
    run --separate-stderr env -u FAKE_BIN_LOG bats-stock-tool one
    [ "${status}" -eq "${FAKE_ENV_MISSING_STATUS}" ]
    [ "${stderr}" = "fake bats-stock-tool: FAKE_BIN_LOG is not set" ]
    [ -z "${output}" ]
    [ ! -s "${FAKE_BIN_LOG}" ]
}

@test "a fake setup_fake_bin writes fails, without logging or echoing its canned output, when FAKE_BIN_OUTPUT_DIR is empty" {
    setup_fake_bin bats-stock-tool
    seed_fake_output bats-stock-tool <<< "canned"
    run --separate-stderr env FAKE_BIN_OUTPUT_DIR= bats-stock-tool one
    [ "${status}" -eq "${FAKE_ENV_MISSING_STATUS}" ]
    [ "${stderr}" = "fake bats-stock-tool: FAKE_BIN_OUTPUT_DIR is not set" ]
    [ -z "${output}" ]
    [ ! -s "${FAKE_BIN_LOG}" ]
}

@test "the fake sudo setup_fake_sudo writes fails without logging when FAKE_BIN_LOG is empty" {
    setup_fake_sudo
    run --separate-stderr env FAKE_BIN_LOG= sudo one
    [ "${status}" -eq "${FAKE_ENV_MISSING_STATUS}" ]
    [ "${stderr}" = "fake sudo: FAKE_BIN_LOG is not set" ]
    [ ! -s "${FAKE_BIN_LOG}" ]
}

@test "a fake replace_fake writes fails without logging when FAKE_BIN_LOG is not set" {
    replace_fake bats-replaced-tool <<'EOF'
#!/bin/sh
printf 'bats-replaced-tool %s\n' "$*" >> "${FAKE_BIN_LOG}"
echo "replacement ran"
EOF
    run --separate-stderr env -u FAKE_BIN_LOG bats-replaced-tool one
    [ "${status}" -eq "${FAKE_ENV_MISSING_STATUS}" ]
    [ "${stderr}" = "fake bats-replaced-tool: FAKE_BIN_LOG is not set" ]
    [ -z "${output}" ]
    [ ! -s "${FAKE_BIN_LOG}" ]
}

@test "write_fake_script writes no fake from a script that does not start with a #! line" {
    ensure_fake_bin_dir
    run --separate-stderr write_fake_script "${FAKE_BIN_DIR}/bats-replaced-tool" bats-replaced-tool <<< 'echo "no interpreter"'
    [ "${status}" -eq 1 ]
    [ "${stderr}" = "write_fake_script: the script for bats-replaced-tool does not start with a #! line" ]
    [ ! -e "${FAKE_BIN_DIR}/bats-replaced-tool" ]
}

@test "require_command passes for a command on PATH and fails, naming the missing prerequisite, for one that is not" {
    require_command sh

    run --separate-stderr require_command bats-no-such-command
    [ "${status}" -eq 1 ]
    [ "${stderr}" = "missing prerequisite: bats-no-such-command is not installed" ]
}

@test "require_file passes when any of the files exists and fails, naming the missing prerequisite, when none does" {
    : > "${BATS_TEST_TMPDIR}/present"
    require_file thing "${BATS_TEST_TMPDIR}/absent" "${BATS_TEST_TMPDIR}/present"

    run --separate-stderr require_file thing "${BATS_TEST_TMPDIR}/absent" "${BATS_TEST_TMPDIR}/also-absent"
    [ "${status}" -eq 1 ]
    [ "${stderr}" = "missing prerequisite: thing (none of: ${BATS_TEST_TMPDIR}/absent ${BATS_TEST_TMPDIR}/also-absent)" ]
}

@test "fake_failing_tools fails only the call matching FAKE_TOOL_FAIL, runs the real tool for the rest, and logs each" {
    fake_failing_tools touch
    export FAKE_TOOL_FAIL="^touch ${BATS_TEST_TMPDIR}/refused\$"

    run touch "${BATS_TEST_TMPDIR}/refused"
    [ "${status}" -eq 1 ]
    [ ! -e "${BATS_TEST_TMPDIR}/refused" ]
    touch "${BATS_TEST_TMPDIR}/allowed"
    [ -f "${BATS_TEST_TMPDIR}/allowed" ]
    assert_fake_called "^touch ${BATS_TEST_TMPDIR}/refused\$"
    assert_fake_called "^touch ${BATS_TEST_TMPDIR}/allowed\$"
}

@test "fake_failing_tools fails, naming the tool, when it is not installed" {
    run --separate-stderr fake_failing_tools bats-no-such-command
    [ "${status}" -eq 1 ]
    [ "${stderr}" = "fake_failing_tools: bats-no-such-command is not installed" ]
}

@test "hold_lock_in_background keeps the lock through a log line that does not match its release pattern, then releases it at once on one that does" {
    ensure_fake_bin_dir
    local _lock="${BATS_TEST_TMPDIR}/held.lock" _started
    : > "${_lock}"
    hold_lock_in_background "${_lock}" 30 '^release$'
    run flock -n "${_lock}" true
    [ "${status}" -eq 1 ]
    printf 'release later\n' >> "${FAKE_BIN_LOG}"
    sleep 0.3
    run flock -n "${_lock}" true
    [ "${status}" -eq 1 ]

    _started="${SECONDS}"
    printf 'release\n' >> "${FAKE_BIN_LOG}"
    wait "${LOCK_HOLDER_PID}"
    [ "$((SECONDS - _started))" -lt 10 ]
    flock -n "${_lock}" true
}

@test "hold_lock_in_background releases the lock once its seconds are up when nothing matches its release pattern" {
    ensure_fake_bin_dir
    local _lock="${BATS_TEST_TMPDIR}/held.lock"
    : > "${_lock}"
    hold_lock_in_background "${_lock}" 1 '^never logged$'
    run flock -n "${_lock}" true
    [ "${status}" -eq 1 ]

    wait "${LOCK_HOLDER_PID}"
    flock -n "${_lock}" true
}

@test "hold_lock_in_background refuses a release pattern when FAKE_BIN_LOG is not set" {
    unset FAKE_BIN_LOG
    : > "${BATS_TEST_TMPDIR}/held.lock"
    run --separate-stderr hold_lock_in_background "${BATS_TEST_TMPDIR}/held.lock" 1 '^release$'
    [ "${status}" -eq 1 ]
    [ "${stderr}" = "hold_lock_in_background: a release pattern needs FAKE_BIN_LOG set" ]
    [ ! -e "${BATS_TEST_TMPDIR}/lock-holder-ready" ]
}
