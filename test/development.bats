#!/usr/bin/env bats
# Acceptance tests for settings/scripts/development/. buildcheck/buildtest
# (vendored from credfeto-global-pre-commit/src/scripts, not credfeto/scripts
# - see final migration report) also require benchmark-test-affected,
# latest-target-framework, and dacpac-only-solution as siblings.

load test_helper

DEV_DIR="${SCRIPTS_DIR}/development"
PRE_COMMIT_CHECK="${DEV_DIR}/pre-commit-check"
BUILDCHECK="${DEV_DIR}/buildcheck"
BUILDTEST="${DEV_DIR}/buildtest"

setup() {
    export HOME="${BATS_TEST_TMPDIR}/home"
    mkdir -p "${HOME}"
}

# A dotnet fake whose `tool list`/`tool list --global` output satisfies
# require_dotnet_tool for buildcheck/FunFair.BuildCheck; every other
# subcommand just logs and succeeds, like the plain setup_fake_bin fakes.
setup_fake_dotnet_with_buildcheck_tool() {
    replace_fake dotnet <<'EOF'
#!/bin/sh
printf 'dotnet %s\n' "$*" >> "${FAKE_BIN_LOG}"
case "$1 $2" in
    "tool list")
        printf 'Package Id      Version      Commands\n----------------------------------------\nfunfair.buildcheck   1.0.0   buildcheck\n'
        ;;
esac
exit 0
EOF
}

# ── pre-commit-check ────────────────────────────────────────────────────────

@test "pre-commit-check dies when no hook is found anywhere" {
    git init --quiet "${BATS_TEST_TMPDIR}/repo"
    cd "${BATS_TEST_TMPDIR}/repo"
    run "${PRE_COMMIT_CHECK}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"No pre-commit hook found"* ]]
}

@test "pre-commit-check runs the repo's own hooks/pre-commit" {
    git init --quiet "${BATS_TEST_TMPDIR}/repo"
    cat > "${BATS_TEST_TMPDIR}/repo/.git/hooks/pre-commit" <<'EOF'
#!/bin/sh
echo "ran with: $*"
exit 0
EOF
    chmod +x "${BATS_TEST_TMPDIR}/repo/.git/hooks/pre-commit"
    cd "${BATS_TEST_TMPDIR}/repo"
    run "${PRE_COMMIT_CHECK}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"ran with: --all-files"* ]]
    [[ "${output}" == *"Pre-commit checks passed"* ]]
}

@test "pre-commit-check writes the UTF-8 bytes of its arrow and tick under the C locale" {
    git init --quiet "${BATS_TEST_TMPDIR}/repo"
    printf '#!/bin/sh\nexit 0\n' > "${BATS_TEST_TMPDIR}/repo/.git/hooks/pre-commit"
    chmod +x "${BATS_TEST_TMPDIR}/repo/.git/hooks/pre-commit"
    cd "${BATS_TEST_TMPDIR}/repo"
    run sh -c '"$1" 2>&1 | od -An -v -tx1 | tr -d " \n"' sh "${PRE_COMMIT_CHECK}"
    # The arrow before " Running" and the tick before " Pre".
    [[ "${output}" == *e286922052756e* ]]
    [[ "${output}" == *e29c9320507265* ]]
}

@test "pre-commit-check writes the UTF-8 bytes of its cross under the C locale" {
    git init --quiet "${BATS_TEST_TMPDIR}/repo"
    cd "${BATS_TEST_TMPDIR}/repo"
    run sh -c '"$1" 2>&1 | od -An -v -tx1 | tr -d " \n"' sh "${PRE_COMMIT_CHECK}"
    # The cross before " No".
    [[ "${output}" == *e29c97204e6f* ]]
}

@test "pre-commit-check dies when the repo's hook fails" {
    git init --quiet "${BATS_TEST_TMPDIR}/repo"
    cat > "${BATS_TEST_TMPDIR}/repo/.git/hooks/pre-commit" <<'EOF'
#!/bin/sh
exit 1
EOF
    chmod +x "${BATS_TEST_TMPDIR}/repo/.git/hooks/pre-commit"
    cd "${BATS_TEST_TMPDIR}/repo"
    run "${PRE_COMMIT_CHECK}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"pre-commit hook failed"* ]]
}

# Creates a bare "origin.git" plus a working repo remote-added and pushed to
# it, with a commit already made and identity configured. Returns via globals
# ORIGIN and REPO (both under BATS_TEST_TMPDIR).
setup_origin_and_repo() {
    ORIGIN="${BATS_TEST_TMPDIR}/origin.git"
    REPO="${BATS_TEST_TMPDIR}/repo"
    git init --quiet --bare "${ORIGIN}"
    git init --quiet "${REPO}"
    git -C "${REPO}" config user.email "test@example.com"
    git -C "${REPO}" config user.name "Test"
    git -C "${REPO}" commit --quiet --allow-empty -m "initial"
    git -C "${REPO}" remote add origin "${ORIGIN}"
    git -C "${REPO}" push --quiet -u origin HEAD:main
    git -C "${ORIGIN}" symbolic-ref HEAD refs/heads/main
}

add_passing_hook() {
    cat > "$1/.git/hooks/pre-commit" <<'EOF'
#!/bin/sh
echo "ran with: $*"
exit 0
EOF
    chmod +x "$1/.git/hooks/pre-commit"
}

# Pushes an extra commit to origin's main branch via a throwaway clone, so
# REPO (which doesn't fetch it) becomes behind.
advance_origin_main() {
    ADVANCER="${BATS_TEST_TMPDIR}/advancer"
    git clone --quiet "${ORIGIN}" "${ADVANCER}"
    git -C "${ADVANCER}" config user.email "test@example.com"
    git -C "${ADVANCER}" config user.name "Test"
    git -C "${ADVANCER}" commit --quiet --allow-empty -m "advance"
    git -C "${ADVANCER}" push --quiet origin HEAD:main
}

@test "pre-commit-check passes when branch is up to date with its upstream" {
    setup_origin_and_repo
    add_passing_hook "${REPO}"
    cd "${REPO}"
    run "${PRE_COMMIT_CHECK}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Pre-commit checks passed"* ]]
}

@test "pre-commit-check dies when branch is behind its own upstream" {
    setup_origin_and_repo
    add_passing_hook "${REPO}"
    advance_origin_main
    cd "${REPO}"
    run "${PRE_COMMIT_CHECK}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"behind origin/main"* ]]
}

@test "pre-commit-check checks against the default branch when current branch has no upstream" {
    setup_origin_and_repo
    git -C "${REPO}" checkout --quiet -b feature --no-track origin/main
    add_passing_hook "${REPO}"
    advance_origin_main
    cd "${REPO}"
    run "${PRE_COMMIT_CHECK}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"behind origin/main"* ]]
}

@test "pre-commit-check dies when up to date with its own upstream but behind the default branch" {
    setup_origin_and_repo
    git -C "${REPO}" checkout --quiet -b feature
    git -C "${REPO}" push --quiet -u origin feature
    add_passing_hook "${REPO}"
    advance_origin_main
    cd "${REPO}"
    run "${PRE_COMMIT_CHECK}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"behind origin/main"* ]]
}

@test "pre-commit-check dies when origin cannot be fetched" {
    setup_origin_and_repo
    add_passing_hook "${REPO}"
    git -C "${REPO}" remote set-url origin "${BATS_TEST_TMPDIR}/does-not-exist.git"
    cd "${REPO}"
    run "${PRE_COMMIT_CHECK}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not fetch origin"* ]]
}

@test "pre-commit-check falls back to the globally configured hooksPath" {
    mkdir -p "${BATS_TEST_TMPDIR}/global-hooks"
    cat > "${BATS_TEST_TMPDIR}/global-hooks/pre-commit" <<'EOF'
#!/bin/sh
echo "global hook ran"
exit 0
EOF
    chmod +x "${BATS_TEST_TMPDIR}/global-hooks/pre-commit"

    export GIT_CONFIG_GLOBAL="${BATS_TEST_TMPDIR}/gitconfig"
    git config --global core.hooksPath "${BATS_TEST_TMPDIR}/global-hooks"

    git init --quiet "${BATS_TEST_TMPDIR}/repo"
    cd "${BATS_TEST_TMPDIR}/repo"
    run "${PRE_COMMIT_CHECK}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"global hook ran"* ]]
}

# ── buildcheck ───────────────────────────────────────────────────────────────
# require_dotnet_tool runs before anything else, so every buildcheck test
# needs the FunFair.BuildCheck tool-list gate satisfied one way or another.

# The missing-tool tests stand a dotnet that lists no tool in for the
# machine's, which would list FunFair.BuildCheck wherever whoever runs the
# suite has it installed, and run where git finds no repository, so no
# dotnet-tools.json above the test's directory changes the guidance given.

@test "buildcheck dies with the AI-agent guidance when the required tool is missing and CLAUDECODE=1" {
    setup_fake_bin dotnet
    enter_dir_in_no_repository
    run env CLAUDECODE=1 "${BUILDCHECK}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Required package (FunFair.BuildCheck) is not installed"* ]]
    assert_fake_called '^dotnet tool list$'
    assert_fake_called '^dotnet tool list --global$'
}

@test "buildcheck gives the AI-agent guidance, not the manifest guidance, when a repository above the test's directory has a dotnet-tools.json" {
    setup_fake_bin dotnet
    git init --quiet "${BATS_TEST_TMPDIR}"
    mkdir -p "${BATS_TEST_TMPDIR}/.config"
    printf '{}\n' > "${BATS_TEST_TMPDIR}/.config/dotnet-tools.json"
    enter_dir_in_no_repository
    run env CLAUDECODE=1 "${BUILDCHECK}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Required package (FunFair.BuildCheck) is not installed"* ]]
}

@test "buildcheck dies with a plain message when the required tool is missing and not an AI agent" {
    unset CLAUDECODE
    setup_fake_bin dotnet
    enter_dir_in_no_repository
    run "${BUILDCHECK}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"buildcheck (FunFair.BuildCheck) dotnet tool is not installed"* ]]
    assert_fake_called '^dotnet tool list$'
    assert_fake_called '^dotnet tool list --global$'
}

@test "buildcheck skips (exit 0) when the tool is present but no solution file is found" {
    setup_fake_dotnet_with_buildcheck_tool
    cd "${BATS_TEST_TMPDIR}"
    run "${BUILDCHECK}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"No solution file found"* ]]
}

@test "buildcheck runs dotnet buildcheck against the found solution" {
    setup_fake_dotnet_with_buildcheck_tool
    mkdir -p "${BATS_TEST_TMPDIR}/repo/src"
    printf 'dummy' > "${BATS_TEST_TMPDIR}/repo/src/Foo.slnx"
    cd "${BATS_TEST_TMPDIR}/repo"
    run "${BUILDCHECK}"
    [ "${status}" -eq 0 ]
    assert_fake_called 'buildcheck -Solution .*Foo\.slnx -WarningAsErrors true -PreReleaseBuild true'
}

# ── buildtest ────────────────────────────────────────────────────────────────
# The default path (no ruleset override present) never calls
# require_dotnet_tool, so these don't need the tool-list gate.

@test "buildtest skips (exit 0) when no .csproj files are found" {
    cd "${BATS_TEST_TMPDIR}"
    run "${BUILDTEST}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"No .csproj files found"* ]]
}

@test "buildtest skips (exit 0) when a .csproj exists but no solution file does" {
    mkdir -p "${BATS_TEST_TMPDIR}/repo"
    printf '<Project Sdk="Microsoft.NET.Sdk"></Project>' > "${BATS_TEST_TMPDIR}/repo/Foo.csproj"
    cd "${BATS_TEST_TMPDIR}/repo"
    run "${BUILDTEST}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"No solution file found"* ]]
}

@test "buildtest runs the dotnet pipeline and skips testing a dacpac-only solution" {
    setup_fake_bin dotnet
    mkdir -p "${BATS_TEST_TMPDIR}/repo/src/Foo.Database"
    cd "${BATS_TEST_TMPDIR}/repo"
    git init --quiet
    printf '<Project></Project>' > src/Foo.slnx
    printf '<Project Sdk="MSBuild.Sdk.SqlProj/2.5.0"></Project>' > src/Foo.Database/Foo.Database.csproj

    run "${BUILDTEST}"
    [ "${status}" -eq 0 ]
    assert_fake_called '^dotnet nuget locals http-cache --clear'
    assert_fake_called '^dotnet tool restore'
    assert_fake_called '^dotnet restore'
    assert_fake_called '^dotnet clean'
    assert_fake_called '^dotnet build '
    refute_fake_called '^dotnet test '
    [[ "${output}" == *"Only project in solution is a SQL Server database project (dacpac)"* ]]
    [[ "${output}" == *"Completed"* ]]
}

@test "buildtest dies listing a new untracked ApiCompatSuppressions.xml" {
    setup_fake_bin dotnet
    mkdir -p "${BATS_TEST_TMPDIR}/repo/src/Foo.Database"
    cd "${BATS_TEST_TMPDIR}/repo"
    git init --quiet
    printf '<Project></Project>' > src/Foo.slnx
    printf '<Project Sdk="MSBuild.Sdk.SqlProj/2.5.0"></Project>' > src/Foo.Database/Foo.Database.csproj
    printf '<Suppressions/>' > src/Foo.Database/ApiCompatSuppressions.xml

    run "${BUILDTEST}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"ApiCompatSuppressions.xml was created or modified by the build"* ]]
    [[ "${output}" == *"  "*"Foo.Database/ApiCompatSuppressions.xml"* ]]
}

# A repo whose solution has a ruleset override, so buildtest runs the
# code-analysis tool on a committed .globalconfig holding "original", and a
# dotnet whose code-analysis tool is installed and rewrites the ruleset it is
# given, then fails, as a tool dying part-way would. When
# $FAKE_CODE_ANALYSIS_SIGNAL is set it instead sends buildtest SIGTERM once
# the ruleset is rewritten, as a Ctrl-C landing mid-rewrite would, and
# succeeds, so only the signal handling can restore the ruleset.
setup_buildtest_ruleset_override() {
    replace_fake dotnet <<'EOF'
#!/bin/sh
printf 'dotnet %s\n' "$*" >> "${FAKE_BIN_LOG}"
case "$1 $2" in
    "tool list")
        printf 'Package Id      Version      Commands\n----------------------------------------\ncredfeto.dotnet.code.analysis.overrides.cmd   1.0.0   code-analysis\n'
        ;;
esac
if [ "$1" = "code-analysis" ]; then
    printf 'rewritten\n' > "$4"
    if [ -n "${FAKE_CODE_ANALYSIS_SIGNAL:-}" ]; then
        kill -TERM "${PPID}"
        exit 0
    fi
    exit 1
fi
exit 0
EOF
    mkdir -p "${BATS_TEST_TMPDIR}/repo/src/Foo"
    cd "${BATS_TEST_TMPDIR}/repo" || return 1
    git init --quiet
    printf 'original\n' > .globalconfig
    git add .globalconfig
    git -c user.name=test -c user.email=test@example.com commit --quiet -m init
    printf '<Project></Project>' > src/Foo.slnx
    printf '<Project Sdk="Microsoft.NET.Sdk"></Project>' > src/Foo/Foo.csproj
    printf '{}' > src/release.rule-settings.json
}

@test "buildtest restores the ruleset when the override tool fails after rewriting it" {
    setup_buildtest_ruleset_override

    run "${BUILDTEST}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to update"* ]]
    assert_fake_called '^dotnet code-analysis globalconfig --ruleset .*/\.globalconfig'
    [ "$(cat .globalconfig)" = "original" ]
}

@test "buildtest restores the ruleset when it is sent SIGTERM after the override tool rewrote it" {
    setup_buildtest_ruleset_override
    export FAKE_CODE_ANALYSIS_SIGNAL=1

    run "${BUILDTEST}"
    [ "${status}" -ne 0 ]
    [[ "${output}" != *"Failed to update"* ]]
    assert_fake_called '^dotnet code-analysis globalconfig --ruleset .*/\.globalconfig'
    refute_fake_called '^dotnet restore'
    [ "$(cat .globalconfig)" = "original" ]
}

@test "buildtest dies with the AI-agent guidance when the override tool is missing and CLAUDECODE=1" {
    setup_buildtest_ruleset_override
    setup_fake_bin dotnet

    run env CLAUDECODE=1 "${BUILDTEST}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Required package (Credfeto.DotNet.Code.Analysis.Overrides.Cmd) is not installed"* ]]
    refute_fake_called '^dotnet code-analysis'
}

# A repo with one publishable project, and a dotnet whose publish writes a
# file into its --output folder. When $FAKE_PUBLISH_SIGNAL is set it instead
# sends buildtest SIGTERM once the output is written, as a Ctrl-C landing
# mid-publish would, and succeeds, so only the signal handling can remove the
# output. TMPDIR points at an empty folder so leftover output is visible.
setup_buildtest_publish() {
    replace_fake dotnet <<'EOF'
#!/bin/sh
printf 'dotnet %s\n' "$*" >> "${FAKE_BIN_LOG}"
if [ "$1" = "publish" ]; then
    while [ "$#" -gt 0 ]; do
        if [ "$1" = "--output" ]; then
            printf 'published\n' > "$2/Foo"
        fi
        shift
    done
    if [ -n "${FAKE_PUBLISH_SIGNAL:-}" ]; then
        kill -TERM "${PPID}"
    fi
fi
exit 0
EOF
    export TMPDIR="${BATS_TEST_TMPDIR}/publish-tmp"
    mkdir -p "${TMPDIR}" "${BATS_TEST_TMPDIR}/repo/src/Foo"
    cd "${BATS_TEST_TMPDIR}/repo" || return 1
    git init --quiet
    printf '<Project></Project>' > src/Foo.slnx
    printf '<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net10.0</TargetFramework><IsPublishable>true</IsPublishable></PropertyGroup></Project>' > src/Foo/Foo.csproj
}

@test "buildtest removes the publish output after publishing" {
    setup_buildtest_publish

    run "${BUILDTEST}"
    [ "${status}" -eq 0 ]
    assert_fake_called '^dotnet publish .*Foo\.csproj .*--output .*/publish-tmp/buildtest-publish\.'
    [ -z "$(ls -A "${TMPDIR}")" ]
}

@test "buildtest removes the publish output when it is sent SIGTERM during publish" {
    setup_buildtest_publish
    export FAKE_PUBLISH_SIGNAL=1

    run "${BUILDTEST}"
    [ "${status}" -ne 0 ]
    assert_fake_called '^dotnet publish .*Foo\.csproj'
    [[ "${output}" != *"Completed"* ]]
    [ -z "$(ls -A "${TMPDIR}")" ]
}

# ── benchmark-test-affected ─────────────────────────────────────────────────

BENCHMARK_TEST_AFFECTED="${DEV_DIR}/benchmark-test-affected"

# Creates a solution with a library and a benchmark test project whose
# ProjectReference Include is the given value.
# Usage: make_bench_solution <project-reference-include>
make_bench_solution() {
    SOLUTION="${BATS_TEST_TMPDIR}/solution"
    mkdir -p "${SOLUTION}/Lib" "${SOLUTION}/Other" "${SOLUTION}/Foo.Benchmark.Tests"
    printf '<Project />\n' > "${SOLUTION}/Lib/Lib.csproj"
    printf '<Project><ItemGroup><ProjectReference Include="%s" /></ItemGroup></Project>\n' "$1" \
        > "${SOLUTION}/Foo.Benchmark.Tests/Foo.Benchmark.Tests.csproj"
}

# Turns the solution into a git repo with one staged file.
# Usage: stage_in_bench_solution <path-in-solution>
stage_in_bench_solution() {
    git init --quiet "${SOLUTION}"
    printf 'class C {}\n' > "${SOLUTION}/$1"
    git -C "${SOLUTION}" add "$1"
}

@test "benchmark-test-affected lists every benchmark when the solution is not a git repo" {
    make_bench_solution '..\Lib\Lib.csproj'
    # A repository above the test's directory with an unrelated change
    # staged, as the checkout whoever runs the suite has TMPDIR in may be,
    # would make the script list nothing, so git is stopped from finding it.
    git init --quiet "${BATS_TEST_TMPDIR}"
    printf 'class C {}\n' > "${BATS_TEST_TMPDIR}/Unrelated.cs"
    git -C "${BATS_TEST_TMPDIR}" add Unrelated.cs
    enter_dir_in_no_repository

    run "${BENCHMARK_TEST_AFFECTED}" "${SOLUTION}"
    [ "${status}" -eq 0 ]
    [ "${output}" = "Foo.Benchmark.Tests/Foo.Benchmark.Tests.csproj" ]
}

@test "benchmark-test-affected lists a benchmark whose referenced project has a staged change" {
    make_bench_solution '..\Lib\Lib.csproj'
    stage_in_bench_solution Lib/Changed.cs

    run "${BENCHMARK_TEST_AFFECTED}" "${SOLUTION}"
    [ "${status}" -eq 0 ]
    [ "${output}" = "Foo.Benchmark.Tests/Foo.Benchmark.Tests.csproj" ]
}

@test "benchmark-test-affected lists nothing when only an unrelated project has a staged change" {
    make_bench_solution '..\Lib\Lib.csproj'
    stage_in_bench_solution Other/Changed.cs

    run "${BENCHMARK_TEST_AFFECTED}" "${SOLUTION}"
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
}

@test "benchmark-test-affected lists every benchmark when a build file in the solution folder has a staged change" {
    make_bench_solution '..\Lib\Lib.csproj'
    stage_in_bench_solution Shared.props

    run "${BENCHMARK_TEST_AFFECTED}" "${SOLUTION}"
    [ "${status}" -eq 0 ]
    [ "${output}" = "Foo.Benchmark.Tests/Foo.Benchmark.Tests.csproj" ]
}

@test "benchmark-test-affected does not treat a build file in a project subfolder as solution-wide" {
    make_bench_solution '..\Lib\Lib.csproj'
    stage_in_bench_solution Other/Nested.props

    run "${BENCHMARK_TEST_AFFECTED}" "${SOLUTION}"
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
}

@test "benchmark-test-affected stops when it cannot record an unresolvable reference" {
    # shellcheck disable=SC2016 # an MSBuild property, not a shell expansion
    make_bench_solution '$(LibDir)\Lib.csproj'
    stage_in_bench_solution Lib/Changed.cs

    # A mktemp that hands out a fixed name, so the test can put a folder
    # where the unresolved-references file goes before the script writes to
    # it; no uid can append to a folder.
    local _tmp="${BATS_TEST_TMPDIR}/tmp"
    mkdir -p "${_tmp}"
    replace_fake mktemp <<'EOF'
#!/bin/sh
p="${1%.XXXXXXXXXX}"
[ -e "$p" ] || : > "$p"
printf '%s\n' "$p"
EOF
    mkdir "${_tmp}/benchmark-test-affected.unresolved"

    TMPDIR="${_tmp}" run "${BENCHMARK_TEST_AFFECTED}" "${SOLUTION}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to record an unresolvable reference in ${_tmp}/benchmark-test-affected.unresolved"* ]]
}

@test "benchmark-test-affected removes its temporary files when it is sent SIGTERM" {
    make_bench_solution '..\Lib\Lib.csproj'
    stage_in_bench_solution Lib/Changed.cs
    local _tmp="${BATS_TEST_TMPDIR}/tmp"
    mkdir -p "${_tmp}"
    # awk runs once, after the temporary files exist, so a SIGTERM sent from
    # it lands as a Ctrl-C mid-run would.
    replace_fake awk <<'EOF'
#!/bin/sh
kill -TERM "${PPID}"
exit 0
EOF

    TMPDIR="${_tmp}" run "${BENCHMARK_TEST_AFFECTED}" "${SOLUTION}"
    [ "${status}" -ne 0 ]
    [[ "${output}" != *"Foo.Benchmark.Tests"* ]]
    [ -z "$(ls -A "${_tmp}")" ]
}

# ── text conventions ────────────────────────────────────────────────────────

@test "development scripts contain no em dash characters" {
    run grep -rlF "$(printf '\342\200\224')" "${DEV_DIR}"
    [ "${status}" -eq 1 ]
    [ -z "${output}" ]
}
