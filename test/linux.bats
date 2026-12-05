#!/usr/bin/env bats
# Acceptance tests for settings/scripts/linux/. dev-update and dev-install
# have files of their own: linux-dev-update.bats,
# linux-dev-update-publish.bats and linux-dev-install.bats.

load test_helper
load linux_helper

# ── network-online ───────────────────────────────────────────────────────────

@test "network-online exits 0 when NetworkManager reports online" {
    setup_fake_network NetworkManager.service
    run "${LINUX_DIR}/network-online"
    [ "${status}" -eq 0 ]
    assert_fake_called '^nm-online -q -t 0$'
    refute_fake_called '^systemd-networkd-wait-online'
}

@test "network-online exits 1 when NetworkManager reports offline" {
    setup_fake_network NetworkManager.service
    run env FAKE_EXIT_nm_online=2 "${LINUX_DIR}/network-online"
    [ "${status}" -eq 1 ]
}

@test "network-online exits 0 when systemd-networkd reports online" {
    setup_fake_network systemd-networkd.service
    run "${LINUX_DIR}/network-online"
    [ "${status}" -eq 0 ]
    assert_fake_called '^systemd-networkd-wait-online --any --timeout=1 -q$'
    refute_fake_called '^nm-online'
}

@test "network-online exits 1 when systemd-networkd reports offline" {
    setup_fake_network systemd-networkd.service
    run env FAKE_EXIT_systemd_networkd_wait_online=1 "${LINUX_DIR}/network-online"
    [ "${status}" -eq 1 ]
}

@test "network-online exits 255 when neither network manager is active" {
    setup_fake_network none
    run "${LINUX_DIR}/network-online"
    [ "${status}" -eq 255 ]
    [[ "${output}" == *"Neither NetworkManager nor systemd-networkd is active"* ]]
    refute_fake_called '^nm-online'
    refute_fake_called '^systemd-networkd-wait-online'
}

# ── require_network ──────────────────────────────────────────────────────────

# Runs lib/common's require_network against a stand-in network check that
# exits with the given status.
# Usage: run_require_network <status>
run_require_network() {
    local _check="${BATS_TEST_TMPDIR}/network-check"
    printf '#!/bin/sh\nexit %s\n' "$1" > "${_check}"
    chmod +x "${_check}"
    run sh -c '. "$1"; require_network "$2"; echo "carried on"' sh "${REPO_DIR}/lib/common" "${_check}"
}

@test "require_network returns when the network check succeeds" {
    run_require_network 0
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"carried on"* ]]
}

@test "require_network dies reporting no network connection when the check exits 1" {
    run_require_network 1
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"No network connection"* ]]
    [[ "${output}" != *"carried on"* ]]
}

@test "require_network dies reporting no supported network manager when the check exits 255" {
    run_require_network 255
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"No supported network manager (NetworkManager or systemd-networkd) is running"* ]]
    [[ "${output}" != *"No network connection"* ]]
    [[ "${output}" != *"carried on"* ]]
}

@test "require_network dies naming any other exit status of the check" {
    run_require_network 127
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"failed with exit status 127"* ]]
    [[ "${output}" != *"No network connection"* ]]
    [[ "${output}" != *"carried on"* ]]
}

# ── clone_reference_repo ─────────────────────────────────────────────────────

# Runs lib/common's clone_reference_repo for dnyw4l3n13/claude against the
# real git, with the reference tree at the given directory, which must
# already hold a claude directory so nothing is cloned. git never searches
# above BATS_TEST_TMPDIR, so the result does not depend on where the tests
# are run from.
# Usage: run_clone_reference_repo <reference-dir>
run_clone_reference_repo() {
    run sh -c 'DEV_REFERENCE_DIR="$2" GIT_CEILING_DIRECTORIES="$3"; export DEV_REFERENCE_DIR GIT_CEILING_DIRECTORIES; . "$1"; clone_reference_repo dnyw4l3n13/claude; echo "carried on"' \
        sh "${REPO_DIR}/lib/common" "$1" "${BATS_TEST_TMPDIR}"
}

@test "clone_reference_repo accepts an existing directory that is a git clone" {
    local _ref="${BATS_TEST_TMPDIR}/reference"
    git init -q "${_ref}/claude"
    run_clone_reference_repo "${_ref}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"carried on"* ]]
    [[ "${output}" != *"Cloning"* ]]
}

@test "clone_reference_repo dies naming an existing directory that is not a git clone but sits inside another repo" {
    local _parent="${BATS_TEST_TMPDIR}/dotfiles"
    git init -q "${_parent}"
    mkdir -p "${_parent}/reference/claude"
    # Precondition: plain git run there acts on the enclosing repo.
    [ "$(GIT_CEILING_DIRECTORIES="${BATS_TEST_TMPDIR}" git -C "${_parent}/reference/claude" rev-parse --show-toplevel)" = "$(readlink -f "${_parent}")" ]
    run_clone_reference_repo "${_parent}/reference"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"${_parent}/reference/claude exists but is not a git clone; move or delete it, then re-run"* ]]
    [[ "${output}" != *"carried on"* ]]
}

@test "clone_reference_repo dies naming an existing directory that is in no git repo at all" {
    local _ref="${BATS_TEST_TMPDIR}/reference"
    mkdir -p "${_ref}/claude"
    run_clone_reference_repo "${_ref}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"${_ref}/claude exists but is not a git clone"* ]]
    [[ "${output}" != *"carried on"* ]]
}

# ── install-fp ───────────────────────────────────────────────────────────────

@test "install-fp stops at the first flatpak that fails to install" {
    setup_fake_bin flatpak
    run env FAKE_EXIT_flatpak=1 "${LINUX_DIR}/install-fp"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to install com.brave.Browser"* ]]
    [[ "${output}" != *"All flatpak packages installed"* ]]
    [ "$(grep -c '^flatpak install -y ' "${FAKE_BIN_LOG}")" -eq 1 ]
}

@test "install-fp installs every candidate flatpak package" {
    setup_fake_bin flatpak
    run "${LINUX_DIR}/install-fp"
    [ "${status}" -eq 0 ]
    assert_fake_called '^flatpak install -y com\.brave\.Browser$'
    assert_fake_called '^flatpak install -y org\.mozilla\.firefox$'
    assert_fake_called '^flatpak install -y com\.opera\.Opera$'
    assert_fake_called '^flatpak install -y com\.discordapp\.Discord$'
    assert_fake_called '^flatpak install -y com\.spotify\.Client$'
    assert_fake_called '^flatpak install -y com\.todoist\.Todoist$'
    assert_fake_called '^flatpak install -y com\.bitwarden\.desktop$'
    assert_fake_called '^flatpak install -y org\.mozilla\.Thunderbird$'
    assert_fake_called '^flatpak install -y com\.github\.iwalton3\.jellyfin-media-player$'
    assert_fake_called '^flatpak install -y com\.ktechpit\.whatsie$'
    [ "$(grep -c '^flatpak install -y ' "${FAKE_BIN_LOG}")" -eq 10 ]
    [[ "${output}" == *"All flatpak packages installed"* ]]
}

# ── logout ───────────────────────────────────────────────────────────────────

@test "logout updates/cleans flatpaks then runs a full pacman/AUR upgrade" {
    setup_fake_bin flatpak yay
    run "${LINUX_DIR}/logout"
    [ "${status}" -eq 0 ]
    assert_fake_called '^flatpak update -y'
    assert_fake_called '^flatpak uninstall --unused -y'
    assert_fake_called '^yay -Syu --noconfirm'
}

# ── login ────────────────────────────────────────────────────────────────────

setup_fake_flatpak_with_installed() {
    # $1: newline-separated list of installed app IDs `flatpak list` reports.
    # Any further arguments are more tools to fake via setup_fake_bin.
    setup_fake_bin "${@:2}"
    replace_fake flatpak <<EOF
#!/bin/sh
printf 'flatpak %s\n' "\$*" >> "\${FAKE_BIN_LOG}"
if [ "\$1 \$2" = "list --app" ]; then
    printf '%s\n' "$1"
fi
exit 0
EOF
}

# Runs login with a PATH of the fakes plus links to only the host tools login
# itself uses, so whether streamlink and stream are installed on the host
# cannot change what it does: a real stream never exits and would hold bats'
# output open.
run_login() {
    local _host_tools="${BATS_TEST_TMPDIR}/login-host-tools" _tool
    mkdir -p "${_host_tools}"
    for _tool in dirname readlink grep; do
        ln -sf "$(type -P "${_tool}")" "${_host_tools}/${_tool}"
    done
    run env PATH="${FAKE_BIN_DIR}:${_host_tools}" "${LINUX_DIR}/login"
}

@test "login only launches candidate apps that are actually installed" {
    setup_fake_flatpak_with_installed "$(printf 'com.discordapp.Discord\norg.mozilla.firefox\ncom.some.UnrelatedApp')"
    run_login
    [ "${status}" -eq 0 ]
    assert_fake_called '^flatpak run com\.discordapp\.Discord$'
    assert_fake_called '^flatpak run org\.mozilla\.firefox$'
    refute_fake_called '^flatpak run com\.some\.UnrelatedApp'
    refute_fake_called '^flatpak run com\.spotify\.Client'
    [[ "${output}" == *"Login complete"* ]]
}

@test "login gives Brave its Ozone/Wayland flags, no other app gets them" {
    setup_fake_flatpak_with_installed "$(printf 'com.brave.Browser\ncom.discordapp.Discord')"
    run_login
    [ "${status}" -eq 0 ]
    assert_fake_called '^flatpak run com\.brave\.Browser --enable-feature=UseOzonePlatform --ozone-platform=wayland'
    assert_fake_called '^flatpak run com\.discordapp\.Discord$'
}

@test "login starts the paults_aquaescape stream only when streamlink is installed" {
    setup_fake_flatpak_with_installed "" stream
    run_login
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"streamlink found"* ]]
    refute_fake_called '^stream '
}

@test "login starts the stream when streamlink is present" {
    setup_fake_flatpak_with_installed "" streamlink stream

    run_login
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"streamlink found, starting stream"* ]]
    assert_fake_called '^stream paults_aquaescape$'
}

# -- tmux-here ----------------------------------------------------------------

# A fake tmux that logs every call and reports has-session as failing (no
# session) unless the marker file $BATS_TEST_TMPDIR/session-exists is present.
setup_fake_tmux() {
    # FAKE_EXIT_tmux would apply to every subcommand of the stock fake, so
    # this one is written out to fail only has-session.
    replace_fake tmux <<EOF
#!/bin/sh
printf 'tmux %s\n' "\$*" >> "\${FAKE_BIN_LOG}"
if [ "\$1" = "has-session" ] && [ ! -f ${BATS_TEST_TMPDIR@Q}/session-exists ]; then
    exit 1
fi
exit 0
EOF
    unset TMUX
}

@test "tmux-here creates a session in the current directory then attaches when none exists" {
    setup_fake_tmux
    mkdir -p "${BATS_TEST_TMPDIR}/my.project"
    cd "${BATS_TEST_TMPDIR}/my.project"

    run "${LINUX_DIR}/tmux-here"
    [ "${status}" -eq 0 ]
    assert_fake_called '^tmux new-session -d -s my_project-[0-9]+ -c .*/my\.project$'
    assert_fake_called '^tmux attach-session -t =my_project-[0-9]+$'
}

@test "tmux-here only attaches when the session already exists" {
    setup_fake_tmux
    touch "${BATS_TEST_TMPDIR}/session-exists"
    mkdir -p "${BATS_TEST_TMPDIR}/proj"
    cd "${BATS_TEST_TMPDIR}/proj"

    run "${LINUX_DIR}/tmux-here"
    [ "${status}" -eq 0 ]
    refute_fake_called 'new-session'
    assert_fake_called '^tmux attach-session -t =proj-[0-9]+$'
}

@test "tmux-here switches client instead of attaching when already inside tmux" {
    setup_fake_tmux
    touch "${BATS_TEST_TMPDIR}/session-exists"
    mkdir -p "${BATS_TEST_TMPDIR}/proj"
    cd "${BATS_TEST_TMPDIR}/proj"

    TMUX=/tmp/fake,1,0 run "${LINUX_DIR}/tmux-here"
    [ "${status}" -eq 0 ]
    refute_fake_called 'attach-session'
    assert_fake_called '^tmux switch-client -t =proj-[0-9]+$'
}

@test "tmux-here gives same-named directories in different places different sessions" {
    setup_fake_tmux
    mkdir -p "${BATS_TEST_TMPDIR}/a/proj" "${BATS_TEST_TMPDIR}/b/proj"

    cd "${BATS_TEST_TMPDIR}/a/proj"
    run "${LINUX_DIR}/tmux-here"
    cd "${BATS_TEST_TMPDIR}/b/proj"
    run "${LINUX_DIR}/tmux-here"

    [ "$(grep '^tmux attach-session' "${FAKE_BIN_LOG}" | sort -u | wc -l)" -eq 2 ]
}

@test "a fake reads its marker file under a temporary directory whose name holds a quote, a dollar and a backslash" {
    local BATS_TEST_TMPDIR="${BATS_TEST_TMPDIR}/odd\"\$name\\dir"
    mkdir -p "${BATS_TEST_TMPDIR}/proj"
    setup_fake_tmux
    touch "${BATS_TEST_TMPDIR}/session-exists"
    cd "${BATS_TEST_TMPDIR}/proj"

    run "${LINUX_DIR}/tmux-here"
    [ "${status}" -eq 0 ]
    refute_fake_called 'new-session'
    assert_fake_called '^tmux attach-session -t =proj-[0-9]+$'
}
