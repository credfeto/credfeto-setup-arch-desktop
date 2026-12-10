#!/usr/bin/env bats
# Acceptance tests for settings/scripts/general/, other than
# install-latest-dotnet, which general-install-latest-dotnet.bats covers.

bats_require_minimum_version 1.5.0

load test_helper

GENERAL_DIR="${SCRIPTS_DIR}/general"

setup() {
    export HOME="${BATS_TEST_TMPDIR}/home"
    # Where wallpaper keeps its clone of the wallpapers repo.
    WALLPAPERS_DIR="${HOME}/work/thirdparty/wallpapers"
    mkdir -p "${HOME}"
}

# ── mkrelease ────────────────────────────────────────────────────────────────

@test "mkrelease dies when no release is given" {
    run "${GENERAL_DIR}/mkrelease"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Invalid release"* ]]
}

@test "mkrelease dies when not in a git repository" {
    # Stands in for a repository above the test's directory, such as the
    # checkout whoever runs the suite has TMPDIR in.
    git init --quiet "${BATS_TEST_TMPDIR}"
    enter_dir_in_no_repository
    run "${GENERAL_DIR}/mkrelease" 1.2.3
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Not in a git repository"* ]]
}

@test "mkrelease dies when CHANGELOG.md is missing" {
    git init --quiet "${BATS_TEST_TMPDIR}/repo"
    cd "${BATS_TEST_TMPDIR}/repo"
    run "${GENERAL_DIR}/mkrelease" 1.2.3
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"CHANGELOG.md not found"* ]]
}

@test "mkrelease updates the changelog, commits, and pushes" {
    # Real git sets up the fixture; only stubbed afterwards for the actual
    # script invocation, so `git init` etc. above aren't shadowed too.
    git init --quiet "${BATS_TEST_TMPDIR}/repo"
    printf '# Changelog\n' > "${BATS_TEST_TMPDIR}/repo/CHANGELOG.md"
    cd "${BATS_TEST_TMPDIR}/repo"

    setup_fake_bin dotnet git
    # Fake git needs to answer rev-parse --show-toplevel with a real path.
    seed_fake_output git <<< "${BATS_TEST_TMPDIR}/repo"

    run "${GENERAL_DIR}/mkrelease" 1.2.3
    [ "${status}" -eq 0 ]
    assert_fake_called '^dotnet changelog -c 1\.2\.3'
    assert_fake_called '^git commit .*CHANGELOG\.md -mChangelog for 1\.2\.3 -n'
    assert_fake_called '^git push --no-verify'
    [[ "${output}" == *"Released 1.2.3"* ]]
}

# ── stream ───────────────────────────────────────────────────────────────────
# The success path is an unbounded `while true; do ...; sleep 60; done` loop -
# not safe to exercise even via stubs, so only the argument-validation path
# is tested.

@test "stream dies when no streamer is given" {
    run "${GENERAL_DIR}/stream"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Streamer not specified"* ]]
}

# ── wallpaper ────────────────────────────────────────────────────────────────

# Creates the wallpapers directory and has the fake git report it as its own
# work tree's top level, so wallpaper treats it as a clone.
# Usage: make_wallpapers_clone
make_wallpapers_clone() {
    mkdir -p "${WALLPAPERS_DIR}"
    readlink -f "${WALLPAPERS_DIR}" | seed_fake_output git
}

@test "wallpaper clones the wallpapers repo when absent, exits cleanly if still absent after" {
    setup_fake_bin git
    run "${GENERAL_DIR}/wallpaper"
    [ "${status}" -eq 0 ]
    assert_fake_called "clone https://gitlab.com/credfeto/wallpapers.git"
    [[ "${output}" == *"Could not find"*"wallpapers"* ]]
}

@test "wallpaper picks a random jpg, copies it to Pictures/Backgrounds" {
    # cp is faked: the script deliberately uses `cp --reflink=auto` (a real btrfs
    # CoW copy on the target desktop, not something to weaken), which errors
    # with "Operation not supported" on a non-CoW test filesystem (e.g. tmpfs
    # under BATS_TEST_TMPDIR), and a failed copy now stops the script.
    setup_fake_bin git cp
    # Real desktops already have ~/Pictures via xdg-user-dirs; the script
    # only mkdir's the Backgrounds subfolder (not -p), so this precondition
    # is part of the fixture, not something the script itself guarantees.
    mkdir -p "${HOME}/Pictures"
    make_wallpapers_clone
    printf 'fake-jpg-1' > "${WALLPAPERS_DIR}/one.jpg"
    printf 'fake-jpg-2' > "${WALLPAPERS_DIR}/two.jpg"

    run "${GENERAL_DIR}/wallpaper"
    [ "${status}" -eq 0 ]
    assert_fake_called '^git -C .*wallpapers pull'
    assert_fake_called '^cp --reflink=auto -f .*\.jpg .*/Pictures/Backgrounds/dt\.jpg$'
    [[ "${output}" == *"Selected wallpaper:"* ]]
    [ -L "${HOME}/Pictures/Backgrounds/dt-link.jpg" ]
}

@test "wallpaper stops when copying the wallpaper fails and never links it" {
    setup_fake_bin git cp
    mkdir -p "${HOME}/Pictures"
    make_wallpapers_clone
    printf 'fake-jpg-1' > "${WALLPAPERS_DIR}/one.jpg"

    run env FAKE_EXIT_cp=1 "${GENERAL_DIR}/wallpaper"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not copy"*"dt.jpg"* ]]
    [ ! -e "${HOME}/Pictures/Backgrounds/dt-link.jpg" ]
}

@test "wallpaper continues when updating the wallpapers clone fails" {
    setup_fake_bin git cp
    make_wallpapers_clone
    printf 'fake-jpg-1' > "${WALLPAPERS_DIR}/one.jpg"
    # rev-parse passes (seeded output), but the pull exits non-zero.
    replace_fake git <<EOF
#!/bin/sh
printf 'git %s\n' "\$*" >> "\${FAKE_BIN_LOG}"
[ "\$3" = pull ] && exit 1
readlink -f "${WALLPAPERS_DIR}"
exit 0
EOF
    run "${GENERAL_DIR}/wallpaper"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Could not update"* ]]
    [[ "${output}" == *"Selected wallpaper:"* ]]
}

@test "wallpaper dies naming a wallpapers directory that is not a git clone, and never pulls" {
    setup_fake_bin git
    mkdir -p "${WALLPAPERS_DIR}"
    # The fake git prints nothing for rev-parse, as for a directory that is
    # in no repo of its own.
    run "${GENERAL_DIR}/wallpaper"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"${WALLPAPERS_DIR} exists but is not a git clone"* ]]
    assert_fake_called '^git -C .*wallpapers rev-parse --show-toplevel$'
    refute_fake_called 'pull'
}

@test "wallpaper does not attempt to copy into an empty Zoom virtual-background directory" {
    setup_fake_bin git cp
    mkdir -p "${HOME}/Pictures"
    make_wallpapers_clone
    printf 'fake-jpg-1' > "${WALLPAPERS_DIR}/one.jpg"
    # Present, but with no "{...}"-named subfolder yet - e.g. Zoom's virtual
    # background picker was opened but no custom background added.
    mkdir -p "${HOME}/.var/app/us.zoom.Zoom/.zoom/data/VirtualBkgnd_Custom"

    run "${GENERAL_DIR}/wallpaper"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"cp: missing"* ]]
    [[ "${output}" != *"omitting"* ]]
}

# ── install-dotnet-tools ───────────────────────────────────────────────────

# Fake dotnet that logs each call with the folder it ran from, so tests can
# check the install and update scripts act on the HOME tool manifest.
# `tool list` prints the tools in FAKE_DOTNET_LOCAL_TOOLS or
# FAKE_DOTNET_GLOBAL_TOOLS (one local and one global tool when unset), for
# update-dotnet-tools and for install-dotnet-tools --reinstall. A call whose arguments match the grep -E pattern in
# FAKE_DOTNET_FAIL still prints its output, then exits 1; every other call
# exits 0. All three are read when dotnet runs, so a test sets them with
# `run env`.
fake_dotnet_logging_pwd() {
    replace_fake dotnet <<'EOF'
#!/bin/sh
printf 'dotnet %s PWD=%s\n' "$*" "${PWD}" >> "${FAKE_BIN_LOG}"
case "$1 $2" in
    "tool list")
        if [ "$3" = "--local" ]; then
            tools="${FAKE_DOTNET_LOCAL_TOOLS:-localtool}"
        else
            tools="${FAKE_DOTNET_GLOBAL_TOOLS:-globaltool}"
        fi
        printf 'Package Id      Version\n-----------------------\n'
        for tool in ${tools}; do
            printf '%-15s 1.0.0\n' "${tool}"
        done
        ;;
esac
if [ -n "${FAKE_DOTNET_FAIL:-}" ] && printf '%s\n' "$*" | grep -qE "${FAKE_DOTNET_FAIL}"; then
    exit 1
fi
exit 0
EOF
}

# Every tool install-dotnet-tools installs, as the lower-case package ids
# `dotnet tool list --local` prints for a manifest that already has them all.
# TOOL_COUNT, derived from it, is how many tools every full run installs.
ALL_TOOLS_IN_MANIFEST="credfeto.build.dotnet.server credfeto.build.node.server credfeto.changelog.cmd credfeto.changelog.mcp \
credfeto.dotnet.code.analysis.overrides.cmd credfeto.dotnet.repo.formatter credfeto.dotnet.repo.tools.cmd \
credfeto.git.mcp credfeto.package.push credfeto.package.update dotnet-reportgenerator-globaltool dotnet-script \
funfair.buildcheck funfair.buildversion funfair.content.packager.cmd funfair.content.packagesigner.cmd \
ilspycmd microsoft.sqlpackage sleet tsqllint"
TOOL_COUNT=$(( $(wc -w <<< "${ALL_TOOLS_IN_MANIFEST}") ))

@test "install-dotnet-tools installs every tool once a manifest exists" {
    setup_fake_bin dotnet
    printf '{}' > "${HOME}/dotnet-tools.json"
    run "${GENERAL_DIR}/install-dotnet-tools"
    [ "${status}" -eq 0 ]
    refute_fake_called '^dotnet new tool-manifest'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward Credfeto\.Build\.Dotnet\.Server$'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward Credfeto\.Build\.Node\.Server$'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward Credfeto\.Changelog\.Cmd$'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward Credfeto\.Changelog\.Mcp$'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward Credfeto\.DotNet\.Code\.Analysis\.Overrides\.Cmd$'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward Credfeto\.DotNet\.Repo\.Formatter$'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward Credfeto\.DotNet\.Repo\.Tools\.Cmd$'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward Credfeto\.Git\.Mcp$'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward Credfeto\.Package\.Push$'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward Credfeto\.Package\.Update$'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward dotnet-reportgenerator-globaltool$'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward dotnet-script$'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward FunFair\.BuildCheck$'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward FunFair\.BuildVersion$'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward FunFair\.Content\.Packager\.Cmd$'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward FunFair\.Content\.PackageSigner\.Cmd$'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward ilspycmd$'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward microsoft\.sqlpackage$'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward sleet$'
    assert_fake_called '^dotnet tool install --local --allow-roll-forward TSQLLint$'
    [ "$(grep -c '^dotnet tool install --local --allow-roll-forward ' "${FAKE_BIN_LOG}")" -eq "${TOOL_COUNT}" ]
    [[ "${output}" == *"Done"* ]]
    [[ "${output}" != *"failed"* ]]
}

@test "install-dotnet-tools installs its tools in alphabetical order, ignoring case, with no duplicates" {
    setup_fake_bin dotnet
    printf '{}' > "${HOME}/dotnet-tools.json"
    run "${GENERAL_DIR}/install-dotnet-tools"
    [ "${status}" -eq 0 ]
    # The script installs the tools in TOOLS order, so the install order is
    # the list order. sort -c -u -f fails on any pair out of case-insensitive
    # order and on any case-insensitive duplicate; LC_ALL=C keeps the
    # comparison the same on every machine.
    sed -n 's/^dotnet tool install --local --allow-roll-forward //p' "${FAKE_BIN_LOG}" > "${BATS_TEST_TMPDIR}/tools"
    [ "$(wc -l < "${BATS_TEST_TMPDIR}/tools")" -eq "${TOOL_COUNT}" ]
    run env LC_ALL=C sort -c -u -f "${BATS_TEST_TMPDIR}/tools"
    [ "${status}" -eq 0 ]
}

@test "install-dotnet-tools attempts every tool and reports the counts and the failed tools when some installs fail" {
    fake_dotnet_logging_pwd
    printf '{}' > "${HOME}/dotnet-tools.json"
    run env FAKE_DOTNET_FAIL='^tool install --local --allow-roll-forward (sleet|ilspycmd)$' "${GENERAL_DIR}/install-dotnet-tools"
    [ "${status}" -eq 1 ]
    [ "$(grep -c '^dotnet tool install --local --allow-roll-forward ' "${FAKE_BIN_LOG}")" -eq "${TOOL_COUNT}" ]
    assert_fake_called '^dotnet tool install --local --allow-roll-forward TSQLLint PWD='
    [[ "${output}" == *"$((TOOL_COUNT - 2)) succeeded, 2 failed: ilspycmd sleet"* ]]
    [[ "${output}" != *"Done"* ]]
}

@test "install-dotnet-tools reports every tool as failed when no install succeeds" {
    setup_fake_bin dotnet
    printf '{}' > "${HOME}/dotnet-tools.json"
    run env FAKE_EXIT_dotnet=1 "${GENERAL_DIR}/install-dotnet-tools"
    [ "${status}" -eq 1 ]
    [ "$(grep -c '^dotnet tool install --local --allow-roll-forward ' "${FAKE_BIN_LOG}")" -eq "${TOOL_COUNT}" ]
    [[ "${output}" == *"0 succeeded, ${TOOL_COUNT} failed: Credfeto.Build.Dotnet.Server "* ]]
    [[ "${output}" != *"Done"* ]]
}

@test "install-dotnet-tools runs every install from HOME when started from another folder with a manifest present" {
    fake_dotnet_logging_pwd
    printf '{}' > "${HOME}/dotnet-tools.json"
    mkdir -p "${BATS_TEST_TMPDIR}/elsewhere"
    cd "${BATS_TEST_TMPDIR}/elsewhere"
    run "${GENERAL_DIR}/install-dotnet-tools"
    [ "${status}" -eq 0 ]
    [ "$(grep -c '^dotnet tool install --local --allow-roll-forward ' "${FAKE_BIN_LOG}")" -eq "${TOOL_COUNT}" ]
    [ "$(grep -c "^dotnet tool install --local --allow-roll-forward [^ ]* PWD=${HOME}\$" "${FAKE_BIN_LOG}")" -eq "${TOOL_COUNT}" ]
}

@test "install-dotnet-tools creates the manifest from HOME when started from another folder" {
    fake_dotnet_logging_pwd
    mkdir -p "${BATS_TEST_TMPDIR}/elsewhere"
    cd "${BATS_TEST_TMPDIR}/elsewhere"
    run "${GENERAL_DIR}/install-dotnet-tools"
    # No tool manifest exists and the fake `dotnet new tool-manifest` is a
    # no-op that doesn't create dotnet-tools.json, so the script's own
    # `[ -f "$HOME/dotnet-tools.json" ] || die "No tool manifest"` guard
    # fires - this is the genuine behaviour with any non-functional stub,
    # so it's asserted directly rather than papered over.
    [ "${status}" -eq 1 ]
    assert_fake_called "^dotnet new tool-manifest PWD=${HOME}\$"
    [[ "${output}" == *"No tool manifest"* ]]
}

@test "install-dotnet-tools dies without running dotnet when it cannot change to HOME" {
    setup_fake_bin dotnet
    local missing_home="${BATS_TEST_TMPDIR}/missing-home"
    run env HOME="${missing_home}" "${GENERAL_DIR}/install-dotnet-tools"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not change to ${missing_home}"* ]]
    refute_fake_called '^dotnet '
}

@test "install-dotnet-tools makes no uninstall calls without --reinstall" {
    fake_dotnet_logging_pwd
    printf '{}' > "${HOME}/dotnet-tools.json"
    run "${GENERAL_DIR}/install-dotnet-tools"
    [ "${status}" -eq 0 ]
    [ "$(grep -c '^dotnet tool install --local --allow-roll-forward ' "${FAKE_BIN_LOG}")" -eq "${TOOL_COUNT}" ]
    refute_fake_called '^dotnet tool uninstall '
    refute_fake_called '^dotnet tool list '
}

@test "install-dotnet-tools --reinstall uninstalls then installs every tool in the manifest from HOME" {
    fake_dotnet_logging_pwd
    printf '{}' > "${HOME}/dotnet-tools.json"
    mkdir -p "${BATS_TEST_TMPDIR}/elsewhere"
    cd "${BATS_TEST_TMPDIR}/elsewhere"
    run env FAKE_DOTNET_LOCAL_TOOLS="${ALL_TOOLS_IN_MANIFEST}" "${GENERAL_DIR}/install-dotnet-tools" --reinstall
    [ "${status}" -eq 0 ]
    assert_fake_called "^dotnet tool list --local PWD=${HOME}\$"
    [ "$(grep -c "^dotnet tool uninstall --local [^ ]* PWD=${HOME}\$" "${FAKE_BIN_LOG}")" -eq "${TOOL_COUNT}" ]
    [ "$(grep -c "^dotnet tool install --local --allow-roll-forward [^ ]* PWD=${HOME}\$" "${FAKE_BIN_LOG}")" -eq "${TOOL_COUNT}" ]
    # Each tool's uninstall comes straight before its own install, so the
    # log alternates uninstall and install of the same tool, in TOOLS order.
    sed -n 's/^dotnet tool install --local --allow-roll-forward \([^ ]*\) .*/\1/p' "${FAKE_BIN_LOG}" > "${BATS_TEST_TMPDIR}/installed"
    sed -n 's/^dotnet tool \(uninstall --local\|install --local --allow-roll-forward\) \([^ ]*\) .*/\1 \2/p' "${FAKE_BIN_LOG}" > "${BATS_TEST_TMPDIR}/calls"
    sed 's/.*/uninstall --local &\ninstall --local --allow-roll-forward &/' "${BATS_TEST_TMPDIR}/installed" > "${BATS_TEST_TMPDIR}/expected"
    cmp "${BATS_TEST_TMPDIR}/calls" "${BATS_TEST_TMPDIR}/expected"
    [ "$(log_line_of '^dotnet tool uninstall --local TSQLLint ')" -lt "$(log_line_of '^dotnet tool install --local --allow-roll-forward TSQLLint ')" ]
    [[ "${output}" != *"Could not uninstall"* ]]
    [[ "${output}" == *"Done"* ]]
    [[ "${output}" != *"failed"* ]]
}

@test "install-dotnet-tools --reinstall installs a tool not in the manifest without uninstalling it or warning" {
    fake_dotnet_logging_pwd
    printf '{}' > "${HOME}/dotnet-tools.json"
    # Lower case, as dotnet tool list prints them, while TOOLS has
    # Credfeto.Changelog.Cmd in mixed case.
    run env FAKE_DOTNET_LOCAL_TOOLS='credfeto.changelog.cmd sleet' "${GENERAL_DIR}/install-dotnet-tools" --reinstall
    [ "${status}" -eq 0 ]
    [ "$(grep -c '^dotnet tool uninstall --local ' "${FAKE_BIN_LOG}")" -eq 2 ]
    [ "$(log_line_of '^dotnet tool uninstall --local Credfeto\.Changelog\.Cmd ')" -lt "$(log_line_of '^dotnet tool install --local --allow-roll-forward Credfeto\.Changelog\.Cmd ')" ]
    [ "$(log_line_of '^dotnet tool uninstall --local sleet ')" -lt "$(log_line_of '^dotnet tool install --local --allow-roll-forward sleet ')" ]
    refute_fake_called '^dotnet tool uninstall --local TSQLLint '
    [ "$(grep -c '^dotnet tool install --local --allow-roll-forward ' "${FAKE_BIN_LOG}")" -eq "${TOOL_COUNT}" ]
    [[ "${output}" != *"Could not uninstall"* ]]
    [[ "${output}" == *"Done"* ]]
    [[ "${output}" != *"failed"* ]]
}

@test "install-dotnet-tools --reinstall dies without installing anything when it cannot list the manifest's tools" {
    fake_dotnet_logging_pwd
    printf '{}' > "${HOME}/dotnet-tools.json"
    run env FAKE_DOTNET_FAIL='^tool list --local$' "${GENERAL_DIR}/install-dotnet-tools" --reinstall
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not list the local dotnet tools"* ]]
    refute_fake_called '^dotnet tool (un)?install '
}

@test "install-dotnet-tools --reinstall still installs a tool it could not uninstall and does not count it as failed" {
    fake_dotnet_logging_pwd
    printf '{}' > "${HOME}/dotnet-tools.json"
    run env FAKE_DOTNET_LOCAL_TOOLS="${ALL_TOOLS_IN_MANIFEST}" FAKE_DOTNET_FAIL='^tool uninstall --local (sleet|ilspycmd)$' "${GENERAL_DIR}/install-dotnet-tools" --reinstall
    [ "${status}" -eq 0 ]
    [ "$(log_line_of '^dotnet tool uninstall --local sleet ')" -lt "$(log_line_of '^dotnet tool install --local --allow-roll-forward sleet ')" ]
    [ "$(log_line_of '^dotnet tool uninstall --local ilspycmd ')" -lt "$(log_line_of '^dotnet tool install --local --allow-roll-forward ilspycmd ')" ]
    [ "$(grep -c '^dotnet tool install --local --allow-roll-forward ' "${FAKE_BIN_LOG}")" -eq "${TOOL_COUNT}" ]
    [[ "${output}" == *"⚠ Could not uninstall sleet; installing it anyway"* ]]
    [[ "${output}" == *"Done"* ]]
    [[ "${output}" != *"failed"* ]]
}

@test "install-dotnet-tools --reinstall reports the tools whose install fails" {
    fake_dotnet_logging_pwd
    printf '{}' > "${HOME}/dotnet-tools.json"
    run env FAKE_DOTNET_LOCAL_TOOLS="${ALL_TOOLS_IN_MANIFEST}" FAKE_DOTNET_FAIL='^tool install --local --allow-roll-forward (sleet|ilspycmd)$' "${GENERAL_DIR}/install-dotnet-tools" --reinstall
    [ "${status}" -eq 1 ]
    [ "$(grep -c '^dotnet tool uninstall --local ' "${FAKE_BIN_LOG}")" -eq "${TOOL_COUNT}" ]
    [ "$(grep -c '^dotnet tool install --local --allow-roll-forward ' "${FAKE_BIN_LOG}")" -eq "${TOOL_COUNT}" ]
    [[ "${output}" == *"$((TOOL_COUNT - 2)) succeeded, 2 failed: ilspycmd sleet"* ]]
    [[ "${output}" != *"Done"* ]]
}

@test "install-dotnet-tools dies with its usage without running dotnet when given an unknown argument" {
    setup_fake_bin dotnet
    printf '{}' > "${HOME}/dotnet-tools.json"
    run "${GENERAL_DIR}/install-dotnet-tools" --bogus
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Usage: install-dotnet-tools [--reinstall]"* ]]
    refute_fake_called '^dotnet '
}

@test "install-dotnet-tools dies with its usage without running dotnet when given more than one argument" {
    setup_fake_bin dotnet
    printf '{}' > "${HOME}/dotnet-tools.json"
    run "${GENERAL_DIR}/install-dotnet-tools" --reinstall --reinstall
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Usage: install-dotnet-tools [--reinstall]"* ]]
    refute_fake_called '^dotnet '
}

@test "install-dotnet-tools --help prints its usage and exits 0 without running dotnet" {
    setup_fake_bin dotnet
    printf '{}' > "${HOME}/dotnet-tools.json"
    run "${GENERAL_DIR}/install-dotnet-tools" --help
    [ "${status}" -eq 0 ]
    [ "${output}" = $'\n→ Usage: install-dotnet-tools [--reinstall]' ]
    refute_fake_called '^dotnet '
}

@test "install-dotnet-tools -h prints its usage and exits 0 without running dotnet" {
    setup_fake_bin dotnet
    printf '{}' > "${HOME}/dotnet-tools.json"
    run "${GENERAL_DIR}/install-dotnet-tools" -h
    [ "${status}" -eq 0 ]
    [ "${output}" = $'\n→ Usage: install-dotnet-tools [--reinstall]' ]
    refute_fake_called '^dotnet '
}

# ── update-dotnet-tools ──────────────────────────────────────────────────────

@test "update-dotnet-tools reinstalls global tools locally and updates every local tool" {
    fake_dotnet_logging_pwd
    run "${GENERAL_DIR}/update-dotnet-tools"
    [ "${status}" -eq 0 ]
    assert_fake_called '^dotnet tool uninstall --global globaltool PWD='
    assert_fake_called '^dotnet tool install --local --allow-roll-forward globaltool PWD='
    assert_fake_called '^dotnet tool update --local localtool PWD='
    # The local install comes first, so the global copy is only removed once
    # the tool is installed locally.
    [ "$(log_line_of '^dotnet tool install --local --allow-roll-forward globaltool ')" -lt "$(log_line_of '^dotnet tool uninstall --global globaltool ')" ]
    [[ "${output}" == *"Done"* ]]
    [[ "${output}" != *"failed"* ]]
}

@test "update-dotnet-tools does not reinstall a global tool that is already installed locally" {
    fake_dotnet_logging_pwd
    run env FAKE_DOTNET_GLOBAL_TOOLS=localtool "${GENERAL_DIR}/update-dotnet-tools"
    [ "${status}" -eq 0 ]
    assert_fake_called '^dotnet tool uninstall --global localtool PWD='
    refute_fake_called '^dotnet tool install '
    assert_fake_called '^dotnet tool update --local localtool PWD='
    [[ "${output}" == *"localtool is already installed locally"* ]]
    [[ "${output}" == *"Done"* ]]
}

@test "update-dotnet-tools counts a tool that is both global and local once when all its operations succeed" {
    fake_dotnet_logging_pwd
    # Done prints no counts, so an unrelated tool's failed update makes the
    # counts visible; localtool's uninstall and update both succeed.
    run env FAKE_DOTNET_GLOBAL_TOOLS=localtool FAKE_DOTNET_LOCAL_TOOLS='localtool othertool' \
        FAKE_DOTNET_FAIL='^tool update --local othertool$' "${GENERAL_DIR}/update-dotnet-tools"
    [ "${status}" -eq 1 ]
    assert_fake_called '^dotnet tool uninstall --global localtool PWD='
    assert_fake_called '^dotnet tool update --local localtool PWD='
    [[ "${output}" == *"1 succeeded, 1 failed: othertool"* ]]
}

@test "update-dotnet-tools matches a global tool id against the local tools as a literal string, not a regex" {
    fake_dotnet_logging_pwd
    run env FAKE_DOTNET_GLOBAL_TOOLS=a.b FAKE_DOTNET_LOCAL_TOOLS=axb "${GENERAL_DIR}/update-dotnet-tools"
    [ "${status}" -eq 0 ]
    assert_fake_called '^dotnet tool install --local --allow-roll-forward a\.b PWD='
    assert_fake_called '^dotnet tool uninstall --global a\.b PWD='
    [[ "${output}" != *"a.b is already installed locally"* ]]
}

@test "update-dotnet-tools reports a global tool that is already installed locally as failed when it cannot uninstall it" {
    fake_dotnet_logging_pwd
    run env FAKE_DOTNET_GLOBAL_TOOLS=localtool FAKE_DOTNET_FAIL='^tool uninstall --global localtool$' "${GENERAL_DIR}/update-dotnet-tools"
    [ "${status}" -eq 1 ]
    assert_fake_called '^dotnet tool uninstall --global localtool PWD='
    refute_fake_called '^dotnet tool install '
    assert_fake_called '^dotnet tool update --local localtool PWD='
    [[ "${output}" == *"1 succeeded, 1 failed: localtool"* ]]
    [[ "${output}" != *"Done"* ]]
}

@test "update-dotnet-tools dies without changing any tool when the local tools cannot be listed" {
    fake_dotnet_logging_pwd
    run env FAKE_DOTNET_FAIL='^tool list --local$' "${GENERAL_DIR}/update-dotnet-tools"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not list the local dotnet tools"* ]]
    refute_fake_called '^dotnet tool (uninstall|install|update) '
    [[ "${output}" != *"Done"* ]]
}

@test "update-dotnet-tools dies without changing any tool when the global tools cannot be listed" {
    fake_dotnet_logging_pwd
    run env FAKE_DOTNET_FAIL='^tool list --global$' "${GENERAL_DIR}/update-dotnet-tools"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not list the global dotnet tools"* ]]
    refute_fake_called '^dotnet tool (uninstall|install|update) '
    [[ "${output}" != *"Done"* ]]
}

@test "update-dotnet-tools reports a global tool it installed locally but could not uninstall as failed" {
    fake_dotnet_logging_pwd
    run env FAKE_DOTNET_FAIL='^tool uninstall --global globaltool$' "${GENERAL_DIR}/update-dotnet-tools"
    [ "${status}" -eq 1 ]
    assert_fake_called '^dotnet tool install --local --allow-roll-forward globaltool PWD='
    assert_fake_called '^dotnet tool uninstall --global globaltool PWD='
    [ "$(log_line_of '^dotnet tool install --local --allow-roll-forward globaltool ')" -lt "$(log_line_of '^dotnet tool uninstall --global globaltool ')" ]
    assert_fake_called '^dotnet tool update --local localtool PWD='
    [[ "${output}" == *"1 succeeded, 1 failed: globaltool"* ]]
    [[ "${output}" != *"Done"* ]]
}

@test "update-dotnet-tools keeps the global copy of a tool it could not install locally and reports it as failed" {
    fake_dotnet_logging_pwd
    run env FAKE_DOTNET_FAIL='^tool install --local --allow-roll-forward globaltool$' "${GENERAL_DIR}/update-dotnet-tools"
    [ "${status}" -eq 1 ]
    assert_fake_called '^dotnet tool install --local --allow-roll-forward globaltool PWD='
    refute_fake_called '^dotnet tool uninstall '
    assert_fake_called '^dotnet tool update --local localtool PWD='
    [[ "${output}" == *"1 succeeded, 1 failed: globaltool"* ]]
    [[ "${output}" != *"Done"* ]]
}

@test "update-dotnet-tools reports a local tool it could not update as failed" {
    fake_dotnet_logging_pwd
    run env FAKE_DOTNET_FAIL='^tool update --local localtool$' "${GENERAL_DIR}/update-dotnet-tools"
    [ "${status}" -eq 1 ]
    assert_fake_called '^dotnet tool install --local --allow-roll-forward globaltool PWD='
    assert_fake_called '^dotnet tool update --local localtool PWD='
    [[ "${output}" == *"1 succeeded, 1 failed: localtool"* ]]
    [[ "${output}" != *"Done"* ]]
}

@test "update-dotnet-tools attempts every tool and reports the counts and the failed tools when some operations fail" {
    fake_dotnet_logging_pwd
    run env FAKE_DOTNET_GLOBAL_TOOLS='globala globalb globalc' \
        FAKE_DOTNET_LOCAL_TOOLS='locala localb localc' \
        FAKE_DOTNET_FAIL='^tool (uninstall --global globala|install --local --allow-roll-forward globalb|update --local localc)$' \
        "${GENERAL_DIR}/update-dotnet-tools"
    [ "${status}" -eq 1 ]
    assert_fake_called '^dotnet tool install --local --allow-roll-forward globala PWD='
    assert_fake_called '^dotnet tool uninstall --global globala PWD='
    refute_fake_called '^dotnet tool uninstall --global globalb '
    assert_fake_called '^dotnet tool install --local --allow-roll-forward globalc PWD='
    assert_fake_called '^dotnet tool uninstall --global globalc PWD='
    [ "$(grep -c '^dotnet tool update --local ' "${FAKE_BIN_LOG}")" -eq 3 ]
    [[ "${output}" == *"3 succeeded, 3 failed: globala globalb localc"* ]]
    [[ "${output}" != *"Done"* ]]
}

@test "update-dotnet-tools runs every local list, install and update from HOME when started from another folder" {
    fake_dotnet_logging_pwd
    mkdir -p "${BATS_TEST_TMPDIR}/elsewhere"
    cd "${BATS_TEST_TMPDIR}/elsewhere"
    run "${GENERAL_DIR}/update-dotnet-tools"
    [ "${status}" -eq 0 ]
    assert_fake_called "^dotnet tool list --local PWD=${HOME}\$"
    assert_fake_called "^dotnet tool install --local --allow-roll-forward globaltool PWD=${HOME}\$"
    assert_fake_called "^dotnet tool update --local localtool PWD=${HOME}\$"
    [ "$(grep -c -- '--local' "${FAKE_BIN_LOG}")" -eq 3 ]
}

@test "update-dotnet-tools dies without running dotnet when it cannot change to HOME" {
    setup_fake_bin dotnet
    local missing_home="${BATS_TEST_TMPDIR}/missing-home"
    run env HOME="${missing_home}" "${GENERAL_DIR}/update-dotnet-tools"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not change to ${missing_home}"* ]]
    refute_fake_called '^dotnet '
}

# ── clear-nuget-cache ────────────────────────────────────────────────────────

@test "clear-nuget-cache dies on an unrecognised argument" {
    run "${GENERAL_DIR}/clear-nuget-cache" --bogus
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Unknown argument: --bogus"* ]]
}

@test "clear-nuget-cache empties every folder dotnet lists, including hidden files and paths with spaces, and skips missing ones" {
    setup_fake_bin dotnet
    mkdir -p "${HOME}/.nuget/packages/some.package/1.0.0" "${HOME}/http cache"
    printf 'x\n' > "${HOME}/.nuget/packages/some.package/1.0.0/a.nupkg"
    printf 'x\n' > "${HOME}/http cache/.hidden"
    printf 'http-cache: %s\nglobal-packages: %s\ntemp: %s\n' \
        "${HOME}/http cache" "${HOME}/.nuget/packages/" "${HOME}/missing" | seed_fake_output dotnet
    run "${GENERAL_DIR}/clear-nuget-cache"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"2 NuGet local folder(s) emptied"* ]]
    [ -d "${HOME}/.nuget/packages" ]
    [ -z "$(ls -A "${HOME}/.nuget/packages")" ]
    [ -d "${HOME}/http cache" ]
    [ -z "$(ls -A "${HOME}/http cache")" ]
    grep -q '^dotnet nuget locals all --list$' "${FAKE_BIN_LOG}"
}

@test "clear-nuget-cache refuses the home folder and the folder holding NuGet.Config, empties the rest, and exits non-zero" {
    setup_fake_bin dotnet
    mkdir -p "${HOME}/.nuget/NuGet" "${HOME}/.nuget/packages"
    printf 'config\n' > "${HOME}/.nuget/NuGet/NuGet.Config"
    printf 'x\n' > "${HOME}/keep.txt"
    printf 'x\n' > "${HOME}/.nuget/packages/a.nupkg"
    printf 'plugins-cache: %s\nhttp-cache: %s\nglobal-packages: %s\ntemp: relative/path\n' \
        "${HOME}/.nuget/NuGet" "${HOME}/" "${HOME}/.nuget/packages" | seed_fake_output dotnet
    run "${GENERAL_DIR}/clear-nuget-cache"
    [ "${status}" -eq 1 ]
    [ -f "${HOME}/.nuget/NuGet/NuGet.Config" ]
    [ -f "${HOME}/keep.txt" ]
    [ ! -e "${HOME}/.nuget/packages/a.nupkg" ]
    [[ "${output}" == *"not an absolute path: relative/path"* ]]
    [[ "${output}" == *"One or more NuGet local folders could not be emptied"* ]]
}

@test "clear-nuget-cache dies when dotnet cannot list the folders" {
    setup_fake_bin dotnet
    export FAKE_EXIT_dotnet=1
    run "${GENERAL_DIR}/clear-nuget-cache"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not list the NuGet local folders"* ]]
}
