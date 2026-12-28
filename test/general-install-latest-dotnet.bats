#!/usr/bin/env bats
# Acceptance tests for settings/scripts/general/install-latest-dotnet. The
# rest of settings/scripts/general/ is covered by general.bats.
#
# Static assertions over the script's constructs, plus end-to-end runs with
# DOTNET_INSTALL_ROOT and DOTNET_WORK_ROOT pointed at folders of the test's
# own, against the fakes setup_dotnet_install_fakes makes. Should the script
# stop honouring an override, the run fails rather than touching the host:
# - DOTNET_INSTALL_ROOT: every change to the install root runs under sudo,
#   and the fake sudo refuses any argument naming the real /usr/share/dotnet*.
#   The run lock lives there too, so the same override moves it and the same
#   refusal stops it being created at the real /usr/share/dotnet-install.lock;
# - DOTNET_WORK_ROOT: every work folder and file comes from mktemp, and the
#   fake mktemp refuses any template outside the test's work root. The work
#   folder variable is then left empty, so the clean-up removes nothing.

bats_require_minimum_version 1.5.0

load test_helper

INSTALL_LATEST_DOTNET="${SCRIPTS_DIR}/general/install-latest-dotnet"

setup() {
    export HOME="${BATS_TEST_TMPDIR}/home"
    mkdir -p "${HOME}"
    # The NuGet caches the script clears are found from these, so the
    # caller's own must not leak into a run.
    unset NUGET_PACKAGES XDG_CACHE_HOME XDG_DATA_HOME
}

# The time the fake date reports, and so the name of the new install folder.
DOTNET_TEST_STAMP="20261027T120000Z"
DOTNET_TEST_NEW_INSTALL="dotnet-${DOTNET_TEST_STAMP}"

# The install folder seed_previous_dotnet_install points the live link at.
DOTNET_TEST_PREVIOUS_INSTALL="dotnet-20260101T000000Z"

# Lays out the copy of install-latest-dotnet and its tool-script fakes that
# setup_dotnet_install_fakes describes. A copy rather than a link, as the
# script finds its folder by resolving links to itself.
setup_install_latest_dotnet_copy() {
    local tree="${BATS_TEST_TMPDIR}/repo"
    local tool varname
    DOTNET_TEST_SCRIPT_DIR="${tree}/settings/scripts/general"
    mkdir -p "${DOTNET_TEST_SCRIPT_DIR}" "${tree}/lib" "${tree}/install.d"
    cp "${INSTALL_LATEST_DOTNET}" "${DOTNET_TEST_SCRIPT_DIR}/install-latest-dotnet"
    ln -sfn "${REPO_DIR}/lib/common" "${tree}/lib/common"

    # The .NET environment step writes under /etc, so the copy gets a fake
    # that logs the SDK it was given, then exits with
    # FAKE_EXIT_dotnet_environment, or 0. Its own suite is
    # dotnet-environment.bats.
    write_fake_script "${tree}/install.d/dotnet-environment" dotnet-environment <<'EOF'
#!/bin/sh
printf 'dotnet-environment DOTNET_ENV_SDK_DIR=%s\n' "${DOTNET_ENV_SDK_DIR-unset}" >> "${FAKE_BIN_LOG}"
exit "${FAKE_EXIT_dotnet_environment:-0}"
EOF

    for tool in install-dotnet-tools update-dotnet-tools; do
        varname="FAKE_EXIT_${tool//-/_}"
        write_fake_script "${DOTNET_TEST_SCRIPT_DIR}/${tool}" "${tool}" <<EOF
#!/bin/sh
printf '%s PWD=%s PATH_FIRST=%s dotnet=%s\n' "${tool}" "\${PWD}" "\${PATH%%:*}" "\$(command -v dotnet)" >> "\${FAKE_BIN_LOG}"
exit "\${${varname}:-0}"
EOF
    done
}

# Makes the fakes an end-to-end run needs, and the install and work roots it
# runs against (DOTNET_TEST_WORK_ROOT is exported for the fake mktemp):
# - sudo runs what it is given as the test user, after logging it, unless the
#   command line matches the grep -E pattern in $FAKE_SUDO_FAIL; when it
#   matches the pattern in $FAKE_SUDO_SIGNAL it runs the command, then sends
#   the script the signal named in $FAKE_SUDO_SIGNAL_NAME (default TERM), as a
#   Ctrl-C landing just as that command ends would;
# - mktemp runs the real mktemp, unless its template is outside
#   $DOTNET_TEST_WORK_ROOT, when it fails without creating anything;
# - df reports $FAKE_DF_AVAILABLE_KB (default 100 GiB) free on one filesystem;
# - stat runs the real stat, except that stat -c %d on the work root prints
#   $FAKE_STAT_WORK_ROOT_DEVICE when it is set, as if the work root were on
#   another filesystem from the install root;
# - findmnt runs the real findmnt, except that when $FAKE_FINDMNT_UUID is set,
#   even to nothing, it prints that as the UUID of every path, so a test can
#   give both roots one filesystem UUID or none, and when $FAKE_FINDMNT_FAIL
#   is set it prints a UUID but fails, so the UUID must not be used;
# - date prints DOTNET_TEST_STAMP;
# - curl serves a releases index with a 10.0 and an 11.0 SDK, and "downloads"
#   an SDK by writing its URL to the -o file, or fails when
#   $FAKE_CURL_FAIL_DOWNLOAD is set;
# - tar turns that file into a minimal SDK: a versioned sdk folder and a
#   dotnet that logs each call with the DOTNET_ROOT it saw, and for
#   --list-sdks lists the sdk folders beside it, or nothing when
#   $FAKE_DOTNET_LIST_NOTHING is set;
# - install-dotnet-tools and update-dotnet-tools are fakes beside a copy of
#   the script in DOTNET_TEST_SCRIPT_DIR, which run_install_latest_dotnet
#   runs; see the comment in install-latest-dotnet on the tool scripts for
#   why they are found there rather than on PATH.
#   Each logs its name with the folder it started in, the first PATH entry
#   and the dotnet that PATH finds, then exits with FAKE_EXIT_<tool> (with
#   underscores for hyphens), or 0.
setup_dotnet_install_fakes() {
    DOTNET_TEST_INSTALL_ROOT="${BATS_TEST_TMPDIR}/share"
    export DOTNET_TEST_WORK_ROOT="${BATS_TEST_TMPDIR}/vartmp"
    DOTNET_TEST_LOCK_FILE="${DOTNET_TEST_INSTALL_ROOT}/dotnet-install.lock"
    mkdir -p "${DOTNET_TEST_INSTALL_ROOT}" "${DOTNET_TEST_WORK_ROOT}"
    setup_fake_bin
    setup_install_latest_dotnet_copy

    replace_fake sudo <<'EOF'
#!/bin/sh
printf 'sudo %s\n' "$*" >> "${FAKE_BIN_LOG}"
for arg in "$@"; do
    case "${arg}" in
        /usr/share/dotnet*)
            echo "fake sudo: refusing to touch the real ${arg}" >&2
            exit 1
            ;;
    esac
done
if [ -n "${FAKE_SUDO_FAIL:-}" ] && printf '%s\n' "$*" | grep -qE "${FAKE_SUDO_FAIL}"; then
    exit 1
fi
if [ -n "${FAKE_SUDO_SIGNAL:-}" ] && printf '%s\n' "$*" | grep -qE "${FAKE_SUDO_SIGNAL}"; then
    "$@"
    status=$?
    kill -"${FAKE_SUDO_SIGNAL_NAME:-TERM}" "${PPID}"
    exit "${status}"
fi
exec "$@"
EOF

    # Looked up with the fakes taken off PATH, so the fake cannot find
    # itself when a test sets the fakes up a second time.
    local real_mktemp
    real_mktemp="$(PATH="${PATH#"${FAKE_BIN_DIR}:"}" type -P mktemp)"
    write_fake_script "${FAKE_BIN_DIR}/mktemp" mktemp DOTNET_TEST_WORK_ROOT <<EOF
#!/bin/sh
for template in "\$@"; do :; done
case "\${template}" in
    "\${DOTNET_TEST_WORK_ROOT}"/*) ;;
    *)
        echo "fake mktemp: refusing \${template}, outside the test's work root" >&2
        exit 1
        ;;
esac
exec "${real_mktemp}" "\$@"
EOF

    replace_fake df <<'EOF'
#!/bin/sh
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
printf 'fakefs 999999999 1 %s 1%% /\n' "${FAKE_DF_AVAILABLE_KB:-104857600}"
EOF

    local real_stat
    real_stat="$(PATH="${PATH#"${FAKE_BIN_DIR}:"}" type -P stat)"
    write_fake_script "${FAKE_BIN_DIR}/stat" stat DOTNET_TEST_WORK_ROOT <<EOF
#!/bin/sh
if [ -n "\${FAKE_STAT_WORK_ROOT_DEVICE:-}" ] && [ "\$*" = "-c %d \${DOTNET_TEST_WORK_ROOT}" ]; then
    echo "\${FAKE_STAT_WORK_ROOT_DEVICE}"
    exit 0
fi
exec "${real_stat}" "\$@"
EOF

    local real_findmnt
    real_findmnt="$(PATH="${PATH#"${FAKE_BIN_DIR}:"}" type -P findmnt)"
    write_fake_script "${FAKE_BIN_DIR}/findmnt" findmnt DOTNET_TEST_WORK_ROOT <<EOF
#!/bin/sh
if [ -n "\${FAKE_FINDMNT_FAIL:-}" ]; then
    echo 11111111-2222-3333-4444-555555555555
    exit 1
fi
if [ "\${FAKE_FINDMNT_UUID+set}" = set ]; then
    echo "\${FAKE_FINDMNT_UUID}"
    exit 0
fi
exec "${real_findmnt}" "\$@"
EOF

    replace_fake date <<EOF
#!/bin/sh
echo ${DOTNET_TEST_STAMP}
EOF

    replace_fake curl <<'EOF'
#!/bin/sh
out=""
url=""
while [ $# -gt 0 ]; do
    case "$1" in
        -o) out="$2"; shift ;;
        --max-time | --retry | --retry-delay | --retry-max-time | --user-agent) shift ;;
        -*) ;;
        *) url="$1" ;;
    esac
    shift
done
printf 'curl %s\n' "${url}" >> "${FAKE_BIN_LOG}"
case "${url}" in
    *releases-index.json)
        echo '{"releases-index":[{"channel-version":"10.0","latest-sdk":"10.0.100-bats"},{"channel-version":"11.0","latest-sdk":"11.0.100-bats"}]}'
        ;;
    *)
        [ -z "${FAKE_CURL_FAIL_DOWNLOAD:-}" ] || exit 22
        echo "${url}" > "${out}"
        ;;
esac
EOF

    replace_fake tar <<'EOF'
#!/bin/sh
archive=""
out=""
while [ $# -gt 0 ]; do
    case "$1" in
        -xzf) archive="$2"; shift ;;
        -C) out="$2"; shift ;;
    esac
    shift
done
version="$(sed -n 's|.*/dotnet-sdk-\(.*\)-linux-x64\.tar\.gz$|\1|p' "${archive}")"
mkdir -p "${out}/sdk/${version}"
echo sdk > "${out}/sdk/${version}/file"
cat > "${out}/dotnet" <<'DOTNET'
#!/bin/sh
printf 'dotnet %s DOTNET_ROOT=%s\n' "$*" "${DOTNET_ROOT-unset}" >> "${FAKE_BIN_LOG}"
if [ "$1" = "--list-sdks" ] && [ -z "${FAKE_DOTNET_LIST_NOTHING:-}" ]; then
    root="$(dirname "$0")"
    for sdk in "${root}"/sdk/*; do
        printf '%s [%s/sdk]\n' "$(basename "${sdk}")" "${root}"
    done
fi
exit 0
DOTNET
chmod 755 "${out}/dotnet"
EOF
}

# Runs the copy of install-latest-dotnet setup_dotnet_install_fakes made
# against the test's install and work folders, with DOTNET_ROOT set as a login
# shell would set it. Leading VAR=value arguments are passed on to env.
# Usage: run_install_latest_dotnet [<VAR=value> ...]
run_install_latest_dotnet() {
    # A non-interactive shell cannot trap a signal that was ignored when it
    # started, and a run started over a non-interactive ssh, or under nohup,
    # inherits INT or HUP ignored, so the script's own trap would never fire.
    # perl restores the default dispositions before it execs the script.
    run perl -e '$SIG{$_} = "DEFAULT" for qw(INT TERM HUP); exec @ARGV or die "exec: $!\n"' -- \
        env DOTNET_INSTALL_ROOT="${DOTNET_TEST_INSTALL_ROOT}" DOTNET_WORK_ROOT="${DOTNET_TEST_WORK_ROOT}" \
        DOTNET_ROOT="${DOTNET_TEST_INSTALL_ROOT}/dotnet" "$@" "${DOTNET_TEST_SCRIPT_DIR}/install-latest-dotnet"
}

# Seeds the previous install folder holding a marker file, and points the live
# link at it, as a previous run would have left them.
seed_previous_dotnet_install() {
    setup_dotnet_install_fakes
    mkdir -p "${DOTNET_TEST_INSTALL_ROOT}/${DOTNET_TEST_PREVIOUS_INSTALL}"
    echo previous > "${DOTNET_TEST_INSTALL_ROOT}/${DOTNET_TEST_PREVIOUS_INSTALL}/marker"
    ln -sfn "${DOTNET_TEST_PREVIOUS_INSTALL}" "${DOTNET_TEST_INSTALL_ROOT}/dotnet"
}

# Succeeds when the live link still points at the install
# seed_previous_dotnet_install made.
assert_previous_dotnet_install_live() {
    [ "$(readlink "${DOTNET_TEST_INSTALL_ROOT}/dotnet")" = "${DOTNET_TEST_PREVIOUS_INSTALL}" ]
}

# The names under the install root, one a line, sorted.
dotnet_install_root_listing() {
    find "${DOTNET_TEST_INSTALL_ROOT}" -mindepth 1 -maxdepth 1 -printf '%f\n' | sort
}

# Succeeds when the work root holds no work folder.
work_root_has_no_work_dir() {
    [ -z "$(find "${DOTNET_TEST_WORK_ROOT}" -mindepth 1 -maxdepth 1 -name 'dotnet-install.*')" ]
}

# Succeeds when a failed run left the install seed_previous_dotnet_install made
# live and untouched, with nothing of its own new install or work folder left.
assert_failed_run_left_previous_install() {
    assert_previous_dotnet_install_live
    [ -f "${DOTNET_TEST_INSTALL_ROOT}/${DOTNET_TEST_PREVIOUS_INSTALL}/marker" ]
    [ ! -e "${DOTNET_TEST_INSTALL_ROOT}/${DOTNET_TEST_NEW_INSTALL}" ]
    work_root_has_no_work_dir
}

# Line number of the first line matching the given grep -E pattern, so a test
# can assert ordering rather than mere presence.
first_line_matching() {
    grep -nE -e "$1" "${INSTALL_LATEST_DOTNET}" | head -1 | cut -d: -f1
}

@test "install-latest-dotnet sets a umask that leaves the install world-readable" {
    # Why 022 is needed: see the comment above the umask in
    # install-latest-dotnet.
    grep -qE '^umask 022$' "${INSTALL_LATEST_DOTNET}"
}

@test "install-latest-dotnet sets the umask before it touches the filesystem" {
    # Presence alone is not enough: a umask set after the install directory is
    # created no longer governs anything that matters. Everything that
    # extracts or copies happens after sudo mkdir; the run lock made before it
    # has its mode set explicitly.
    umask_line="$(first_line_matching '^umask ')"
    mkdir_line="$(first_line_matching '^sudo mkdir ')"

    [ -n "${umask_line}" ]
    [ -n "${mkdir_line}" ]
    [ "${umask_line}" -lt "${mkdir_line}" ]
}

@test "install-latest-dotnet makes the installed tree readable and traversable by everyone" {
    # Covers what the umask cannot: see the comment above this chmod in
    # install-latest-dotnet.
    # shellcheck disable=SC2016 # regex escape for a literal $, not a shell expansion
    grep -qE 'sudo chmod -R a\+rX "\$out_path"' "${INSTALL_LATEST_DOTNET}"
}

@test "install-latest-dotnet never invokes a bare dotnet from PATH" {
    # A bare dotnet is not on PATH on a first install: see the comment in
    # install-latest-dotnet on the tool scripts.
    run ! grep -qE '(^|\|\||&&|;)[[:space:]]*dotnet[[:space:]]' "${INSTALL_LATEST_DOTNET}"
}

@test "install-latest-dotnet installs only the 10.0 and 11.0 SDKs" {
    [ "$(grep -c '^VERSIONS_TO_INSTALL=' "${INSTALL_LATEST_DOTNET}")" -eq 1 ]
    grep -qxF 'VERSIONS_TO_INSTALL="10.0 11.0"' "${INSTALL_LATEST_DOTNET}"
}

# Replaces find with one that lists everything the real find does but exits 1
# when listing an extraction folder, as find does when it meets a folder it
# cannot read part-way through, so only its status shows the list is partial.
fail_find_listing_extracted_files() {
    local real_find
    real_find="$(PATH="${PATH#"${FAKE_BIN_DIR}:"}" type -P find)"
    replace_fake find <<EOF
#!/bin/sh
"${real_find}" "\$@"
find_status=\$?
case "\$*" in
    */extract.*) exit 1 ;;
esac
exit "\${find_status}"
EOF
}

@test "install-latest-dotnet stops without switching when listing the extracted SDK fails" {
    seed_previous_dotnet_install
    fail_find_listing_extracted_files

    run_install_latest_dotnet
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not list the files extracted into ${DOTNET_TEST_WORK_ROOT}/dotnet-install."*"/extract."* ]]
    [[ "${output}" != *"Restoring tools"* ]]
    assert_failed_run_left_previous_install
}

@test "install-latest-dotnet stops without switching when copying the files outside the versioned folders fails" {
    seed_previous_dotnet_install
    new_install="${DOTNET_TEST_INSTALL_ROOT}/${DOTNET_TEST_NEW_INSTALL}"

    # Only the dotnet host at the top of the extraction, which is outside
    # every versioned folder, so the versioned copy before it succeeds.
    run_install_latest_dotnet FAKE_SUDO_FAIL='^cp -R .*/extract\.[^/ ]+/dotnet '
    [ "${status}" -eq 1 ]
    [[ "${output}" != *"Could not copy the versioned SDK folders"* ]]
    [[ "${output}" == *"Could not copy ${new_install}/dotnet"* ]]
    [[ "${output}" == *"Could not copy the SDK files into ${new_install}"* ]]
    [[ "${output}" != *"Restoring tools"* ]]
    assert_failed_run_left_previous_install
}

@test "install-latest-dotnet stops, naming the target, when copying the SDK into place fails" {
    seed_previous_dotnet_install
    new_install="${DOTNET_TEST_INSTALL_ROOT}/${DOTNET_TEST_NEW_INSTALL}"

    run_install_latest_dotnet FAKE_SUDO_FAIL='^cp -R '
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not copy ${new_install}/sdk/10.0.100-bats/"* ]]
    [[ "${output}" == *"Could not copy the versioned SDK folders into ${new_install}"* ]]
    [[ "${output}" != *"Restoring tools"* ]]
    assert_failed_run_left_previous_install
}

@test "install-latest-dotnet never removes the live dotnet path" {
    # shellcheck disable=SC2016 # regex escape for a literal $, not a shell expansion
    run ! grep -qE 'rm .*"\$DOTNET_INSTALL_DIR"' "${INSTALL_LATEST_DOTNET}"
    run ! grep -qE 'rm .*/usr/share/dotnet' "${INSTALL_LATEST_DOTNET}"
}

@test "install-latest-dotnet stamps the install folder in the UTC format prune_old_installs matches" {
    # The fake date ignores its format, so no run catches a change to it, and
    # prune_old_installs only removes names matching
    # dotnet-(legacy-)?[0-9]{8}T[0-9]{6}Z: any other format would leave every
    # old install behind.
    # shellcheck disable=SC2016 # literal $ in the script source, not a shell expansion
    grep -qF 'INSTALL_STAMP="$(date -u +%Y%m%dT%H%M%SZ)"' "${INSTALL_LATEST_DOTNET}"
}

@test "install-latest-dotnet makes the switch link with ln -sfn" {
    # No run reaches ln with a switch link left behind by a run killed before
    # its rename, which -f replaces and -n stops ln following into the folder
    # it points at.
    # shellcheck disable=SC2016 # literal $ in the script source, not a shell expansion
    grep -qF 'sudo ln -sfn "$NEW_INSTALL_NAME" "$DOTNET_SWITCH_LINK"' "${INSTALL_LATEST_DOTNET}"
}

@test "install-latest-dotnet works under /var/tmp, not TMPDIR or /tmp" {
    # shellcheck disable=SC2016 # literal $ in the script source, not a shell expansion
    grep -qxF 'DOTNET_WORK_ROOT="${DOTNET_WORK_ROOT:-/var/tmp}"' "${INSTALL_LATEST_DOTNET}"
    # shellcheck disable=SC2016 # literal $ in the script source, not a shell expansion
    grep -qF 'mktemp -d "$DOTNET_WORK_ROOT/dotnet-install.XXXXXXXX"' "${INSTALL_LATEST_DOTNET}"
    # Comments may name them; code may not. The [^r] lets /var/tmp through.
    run ! grep -E '^[^#]*(TMPDIR|(^|[^r])/tmp)' "${INSTALL_LATEST_DOTNET}"
}

@test "install-latest-dotnet takes the run lock, sets the clean-up trap and checks free space before it downloads" {
    trap_line="$(first_line_matching '^trap cleanup EXIT$')"
    lock_line="$(first_line_matching '^flock -n 9 ')"
    space_line="$(first_line_matching '^require_free_space$')"
    work_line="$(first_line_matching '^WORK_DIR="\$\(mktemp ')"
    loop_line="$(first_line_matching '^for VERSION in ')"

    [ -n "${trap_line}" ]
    [ -n "${lock_line}" ]
    [ -n "${space_line}" ]
    [ "${trap_line}" -lt "${work_line}" ]
    [ "${lock_line}" -lt "${space_line}" ]
    [ "${space_line}" -lt "${work_line}" ]
    [ "${work_line}" -lt "${loop_line}" ]
}

@test "install-latest-dotnet installs into a new folder, verifies it, then links the live path to it" {
    seed_previous_dotnet_install
    new_install="${DOTNET_TEST_INSTALL_ROOT}/${DOTNET_TEST_NEW_INSTALL}"

    run_install_latest_dotnet
    [ "${status}" -eq 0 ]
    [ "$(readlink "${DOTNET_TEST_INSTALL_ROOT}/dotnet")" = "${DOTNET_TEST_NEW_INSTALL}" ]
    [ -f "${new_install}/sdk/10.0.100-bats/file" ]
    [ -f "${new_install}/sdk/11.0.100-bats/file" ]
    [ -f "${DOTNET_TEST_INSTALL_ROOT}/${DOTNET_TEST_PREVIOUS_INSTALL}/marker" ]
    [ ! -e "${DOTNET_TEST_INSTALL_ROOT}/dotnet.tmp-link" ]
    work_root_has_no_work_dir

    verify_line="$(log_line_of '^dotnet --list-sdks DOTNET_ROOT=unset$')"
    switch_line="$(log_line_of '^sudo mv -T ')"
    [ -n "${verify_line}" ]
    [ -n "${switch_line}" ]
    [ "${verify_line}" -lt "${switch_line}" ]
    # Why it runs without sudo: see the comment above LISTED_SDKS in
    # install-latest-dotnet.
    refute_fake_called '^sudo .*--list-sdks'
    refute_fake_called "^sudo rm .*${DOTNET_TEST_INSTALL_ROOT}/dotnet( |$)"
    assert_fake_called '^dotnet tool restore '
}

@test "install-latest-dotnet installs then updates the dotnet tools from HOME with the new install first on PATH" {
    seed_previous_dotnet_install
    live="${DOTNET_TEST_INSTALL_ROOT}/dotnet"
    mkdir -p "${BATS_TEST_TMPDIR}/elsewhere"
    cd "${BATS_TEST_TMPDIR}/elsewhere"

    run_install_latest_dotnet
    [ "${status}" -eq 0 ]

    switch_line="$(log_line_of '^sudo mv -T .*/dotnet\.tmp-link ')"
    install_line="$(log_line_of "^install-dotnet-tools PWD=${HOME} PATH_FIRST=${live} dotnet=${live}/dotnet$")"
    update_line="$(log_line_of "^update-dotnet-tools PWD=${HOME} PATH_FIRST=${live} dotnet=${live}/dotnet$")"
    restore_line="$(log_line_of '^dotnet tool restore ')"
    [ -n "${switch_line}" ]
    [ -n "${install_line}" ]
    [ -n "${update_line}" ]
    [ -n "${restore_line}" ]
    [ "${switch_line}" -lt "${install_line}" ]
    [ "${install_line}" -lt "${update_line}" ]
    [ "${update_line}" -lt "${restore_line}" ]
    # install-dotnet-tools installs the dotnet tools and update-dotnet-tools
    # updates every local tool, so a tool step of its own here would only
    # install or update a tool a second time.
    refute_fake_called '^dotnet tool (install|update) '
    refute_fake_called '[Pp][Oo][Ww][Ee][Rr][Ss][Hh][Ee][Ll][Ll]'
}

@test "install-latest-dotnet stops, naming the step, when installing the dotnet tools fails" {
    seed_previous_dotnet_install

    run_install_latest_dotnet FAKE_EXIT_install_dotnet_tools=1
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not install the dotnet tools"* ]]
    [[ "${output}" != *"Done"* ]]
    assert_fake_called '^install-dotnet-tools '
    refute_fake_called '^update-dotnet-tools '
    refute_fake_called '^dotnet tool restore '
}

@test "install-latest-dotnet stops, naming the step, when updating the dotnet tools fails" {
    seed_previous_dotnet_install

    run_install_latest_dotnet FAKE_EXIT_update_dotnet_tools=1
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not update the dotnet tools"* ]]
    [[ "${output}" != *"Done"* ]]
    assert_fake_called '^install-dotnet-tools '
    assert_fake_called '^update-dotnet-tools '
    refute_fake_called '^dotnet tool restore '
}

@test "install-latest-dotnet installs the .NET environment for the live path once it has switched to the new install" {
    seed_previous_dotnet_install

    run_install_latest_dotnet
    [ "${status}" -eq 0 ]

    switch_line="$(log_line_of '^sudo mv -T .*/dotnet\.tmp-link ')"
    environment_line="$(log_line_of "^dotnet-environment DOTNET_ENV_SDK_DIR=${DOTNET_TEST_INSTALL_ROOT}/dotnet$")"
    install_line="$(log_line_of '^install-dotnet-tools ')"
    [ -n "${switch_line}" ]
    [ -n "${environment_line}" ]
    [ -n "${install_line}" ]
    [ "${switch_line}" -lt "${environment_line}" ]
    [ "${environment_line}" -lt "${install_line}" ]
    [ "$(grep -c '^dotnet-environment ' "${FAKE_BIN_LOG}")" -eq 1 ]
}

@test "install-latest-dotnet leaves the .NET environment alone when the install fails" {
    seed_previous_dotnet_install

    run_install_latest_dotnet FAKE_CURL_FAIL_DOWNLOAD=1
    [ "${status}" -eq 1 ]
    assert_failed_run_left_previous_install
    refute_fake_called '^dotnet-environment '
}

@test "install-latest-dotnet stops, naming the step, when installing the .NET environment fails" {
    seed_previous_dotnet_install

    run_install_latest_dotnet FAKE_EXIT_dotnet_environment=1
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not install the .NET environment"* ]]
    [[ "${output}" != *"Done"* ]]
    assert_fake_called '^dotnet-environment '
    refute_fake_called '^install-dotnet-tools '
}

# Seeds the live path as the real folder earlier versions of the script
# installed into, holding a marker file.
seed_legacy_dotnet_install() {
    setup_dotnet_install_fakes
    mkdir -p "${DOTNET_TEST_INSTALL_ROOT}/dotnet"
    echo legacy > "${DOTNET_TEST_INSTALL_ROOT}/dotnet/marker"
}

@test "install-latest-dotnet moves an install that is still a real folder aside rather than deleting it" {
    seed_legacy_dotnet_install

    run_install_latest_dotnet
    [ "${status}" -eq 0 ]
    [ "$(readlink "${DOTNET_TEST_INSTALL_ROOT}/dotnet")" = "${DOTNET_TEST_NEW_INSTALL}" ]
    [ "$(cat "${DOTNET_TEST_INSTALL_ROOT}/dotnet-legacy-${DOTNET_TEST_STAMP}/marker")" = legacy ]
    refute_fake_called "^sudo rm .*${DOTNET_TEST_INSTALL_ROOT}/dotnet( |$)"
}

# The global pre-commit hook resolves dotnet with readlink -f and requires the
# live path to be a symlink to the new timestamped install, so that contract
# is pinned here, on the installer side (#110).
@test "install-latest-dotnet leaves the live path a relative symlink to the new install and keeps the previous install as dotnet-legacy-stamp" {
    seed_legacy_dotnet_install

    run_install_latest_dotnet
    [ "${status}" -eq 0 ]
    [ -L "${DOTNET_TEST_INSTALL_ROOT}/dotnet" ]
    [ "$(readlink "${DOTNET_TEST_INSTALL_ROOT}/dotnet")" = "${DOTNET_TEST_NEW_INSTALL}" ]
    [ "$(readlink -f "${DOTNET_TEST_INSTALL_ROOT}/dotnet")" = "$(readlink -f "${DOTNET_TEST_INSTALL_ROOT}/${DOTNET_TEST_NEW_INSTALL}")" ]
    [ -d "${DOTNET_TEST_INSTALL_ROOT}/dotnet-legacy-${DOTNET_TEST_STAMP}" ]
    [ ! -L "${DOTNET_TEST_INSTALL_ROOT}/dotnet-legacy-${DOTNET_TEST_STAMP}" ]
}

# Succeeds when the folder seed_legacy_dotnet_install made is back at the live
# path, untouched, with nothing of the failed run left beside it but the run
# lock, which is kept for the next run.
assert_legacy_dotnet_install_restored() {
    [ -d "${DOTNET_TEST_INSTALL_ROOT}/dotnet" ]
    [ ! -L "${DOTNET_TEST_INSTALL_ROOT}/dotnet" ]
    [ "$(cat "${DOTNET_TEST_INSTALL_ROOT}/dotnet/marker")" = legacy ]
    [ "$(dotnet_install_root_listing)" = "$(printf '%s\n' dotnet dotnet-install.lock)" ]
    work_root_has_no_work_dir
}

@test "install-latest-dotnet puts a moved-aside install back when the switch link cannot be made" {
    seed_legacy_dotnet_install

    run_install_latest_dotnet FAKE_SUDO_FAIL='^ln -sfn '
    [ "${status}" -eq 1 ]
    assert_legacy_dotnet_install_restored
}

@test "install-latest-dotnet puts a moved-aside install back when the switch rename fails" {
    seed_legacy_dotnet_install

    run_install_latest_dotnet FAKE_SUDO_FAIL='^mv -T .*/dotnet\.tmp-link '
    [ "${status}" -eq 1 ]
    assert_legacy_dotnet_install_restored
}

# The sudo mv -T that moves the legacy folder aside, as opposed to the ones
# that rename the switch link or put the legacy folder back, which
# DOTNET_TEST_SWITCH_OR_RESTORE matches.
DOTNET_TEST_LEGACY_MOVE="^mv -T .*/dotnet .*/dotnet-legacy-${DOTNET_TEST_STAMP}$"
DOTNET_TEST_SWITCH_OR_RESTORE='^mv -T [^ ]*/(dotnet\.tmp-link|dotnet-legacy-[^ ]*) '

@test "install-latest-dotnet names the moved-aside install when it cannot put it back" {
    seed_legacy_dotnet_install
    legacy_install="${DOTNET_TEST_INSTALL_ROOT}/dotnet-legacy-${DOTNET_TEST_STAMP}"

    # Fails both the switch rename and the move back.
    run_install_latest_dotnet FAKE_SUDO_FAIL="${DOTNET_TEST_SWITCH_OR_RESTORE}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not move ${legacy_install} back to ${DOTNET_TEST_INSTALL_ROOT}/dotnet"* ]]
    [ "$(cat "${legacy_install}/marker")" = legacy ]
}

@test "install-latest-dotnet puts a moved-aside install back when signalled just after moving it" {
    seed_legacy_dotnet_install

    run_install_latest_dotnet FAKE_SUDO_SIGNAL="${DOTNET_TEST_LEGACY_MOVE}"
    [ "${status}" -eq 1 ]
    assert_fake_called "^sudo mv .*/dotnet-legacy-${DOTNET_TEST_STAMP}$"
    assert_legacy_dotnet_install_restored
}

@test "install-latest-dotnet leaves the live folder alone when it cannot move it aside" {
    seed_legacy_dotnet_install

    run_install_latest_dotnet FAKE_SUDO_FAIL="${DOTNET_TEST_LEGACY_MOVE}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not move ${DOTNET_TEST_INSTALL_ROOT}/dotnet aside"* ]]
    [[ "${output}" != *"back to"* ]]
    refute_fake_called "^sudo ${DOTNET_TEST_SWITCH_OR_RESTORE#^}"
    assert_legacy_dotnet_install_restored
}

@test "install-latest-dotnet moves the legacy folder aside with mv -T" {
    # shellcheck disable=SC2016 # literal $ in the script source, not a shell expansion
    grep -qF 'sudo mv -T "$DOTNET_INSTALL_DIR" "$LEGACY_INSTALL_DIR"' "${INSTALL_LATEST_DOTNET}"
}

@test "install-latest-dotnet leaves both folders alone when the moved-aside name is already taken" {
    seed_legacy_dotnet_install
    taken="${DOTNET_TEST_INSTALL_ROOT}/dotnet-legacy-${DOTNET_TEST_STAMP}"
    mkdir -p "${taken}"
    echo other > "${taken}/marker"

    run_install_latest_dotnet
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"${taken} already exists"* ]]
    [[ "${output}" != *"back to"* ]]
    refute_fake_called '^sudo mv '
    [ -d "${DOTNET_TEST_INSTALL_ROOT}/dotnet" ]
    [ ! -L "${DOTNET_TEST_INSTALL_ROOT}/dotnet" ]
    [ "$(cat "${DOTNET_TEST_INSTALL_ROOT}/dotnet/marker")" = legacy ]
    [ "$(cat "${taken}/marker")" = other ]
    [ ! -e "${taken}/dotnet" ]
    [ "$(dotnet_install_root_listing)" = "$(printf '%s\n' dotnet dotnet-install.lock "dotnet-legacy-${DOTNET_TEST_STAMP}")" ]
    work_root_has_no_work_dir
}

@test "install-latest-dotnet leaves an install already at the new install's name alone" {
    seed_previous_dotnet_install
    taken="${DOTNET_TEST_INSTALL_ROOT}/${DOTNET_TEST_NEW_INSTALL}"
    mkdir -p "${taken}"
    echo other > "${taken}/marker"

    run_install_latest_dotnet
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"${taken} already exists"* ]]
    refute_fake_called '^sudo mkdir '
    refute_fake_called '^sudo rm '
    refute_fake_called '^curl .*/dotnet-sdk-'
    refute_fake_called '^sudo (ln|mv) '
    assert_previous_dotnet_install_live
    [ -f "${DOTNET_TEST_INSTALL_ROOT}/${DOTNET_TEST_PREVIOUS_INSTALL}/marker" ]
    [ "$(cat "${taken}/marker")" = other ]
    [ "$(dotnet_install_root_listing)" = "$(printf '%s\n' dotnet dotnet-install.lock "${DOTNET_TEST_PREVIOUS_INSTALL}" "${DOTNET_TEST_NEW_INSTALL}" | sort)" ]
    work_root_has_no_work_dir
}

@test "install-latest-dotnet removes the new install folder when signalled just after making it" {
    seed_previous_dotnet_install

    run_install_latest_dotnet FAKE_SUDO_SIGNAL='^mkdir '
    [ "${status}" -eq 1 ]
    assert_fake_called "^sudo mkdir .*/${DOTNET_TEST_NEW_INSTALL}$"
    refute_fake_called '^curl .*/dotnet-sdk-'
    assert_failed_run_left_previous_install
}

@test "install-latest-dotnet removes its work folder when interrupted by INT, TERM or HUP" {
    local signal
    for signal in INT TERM HUP; do
        seed_previous_dotnet_install

        # The work folder is made before the new install folder, so a signal
        # just after the latter is made reaches the script with the former
        # already on disk.
        run_install_latest_dotnet FAKE_SUDO_SIGNAL='^mkdir ' FAKE_SUDO_SIGNAL_NAME="${signal}"
        [ "${status}" -eq 1 ]
        assert_fake_called "^sudo mkdir .*/${DOTNET_TEST_NEW_INSTALL}$"
        work_root_has_no_work_dir
        assert_failed_run_left_previous_install
    done
}

@test "install-latest-dotnet removes its work folder when interrupted by INT or HUP that its caller ignores" {
    local signal
    # As a run over a non-interactive ssh, or under nohup, inherits them.
    trap '' INT HUP
    for signal in INT HUP; do
        seed_previous_dotnet_install

        run_install_latest_dotnet FAKE_SUDO_SIGNAL='^mkdir ' FAKE_SUDO_SIGNAL_NAME="${signal}"
        [ "${status}" -eq 1 ]
        work_root_has_no_work_dir
        assert_failed_run_left_previous_install
    done
}

@test "install-latest-dotnet removes the switch link when signalled just after making it" {
    seed_previous_dotnet_install

    run_install_latest_dotnet FAKE_SUDO_SIGNAL='^ln -sfn '
    [ "${status}" -eq 1 ]
    assert_fake_called '^sudo ln -sfn '
    refute_fake_called '^sudo mv -T '
    [ ! -e "${DOTNET_TEST_INSTALL_ROOT}/dotnet.tmp-link" ]
    [ ! -L "${DOTNET_TEST_INSTALL_ROOT}/dotnet.tmp-link" ]
    assert_failed_run_left_previous_install
}

@test "install-latest-dotnet keeps only the new install and the one it replaced" {
    seed_previous_dotnet_install
    mkdir -p "${DOTNET_TEST_INSTALL_ROOT}/dotnet-20250101T000000Z" \
        "${DOTNET_TEST_INSTALL_ROOT}/dotnet-legacy-20240101T000000Z" \
        "${DOTNET_TEST_INSTALL_ROOT}/dotnet-unrelated"

    run_install_latest_dotnet
    [ "${status}" -eq 0 ]
    # The run lock survives the prune as well.
    [ "$(dotnet_install_root_listing)" = "$(printf '%s\n' dotnet dotnet-install.lock "${DOTNET_TEST_PREVIOUS_INSTALL}" "${DOTNET_TEST_NEW_INSTALL}" dotnet-unrelated | sort)" ]
}

@test "install-latest-dotnet leaves the previous install live and cleans up when a download fails" {
    seed_previous_dotnet_install

    run_install_latest_dotnet FAKE_CURL_FAIL_DOWNLOAD=1
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not download: "* ]]
    assert_failed_run_left_previous_install
}

@test "install-latest-dotnet does not switch to an install that does not list every SDK" {
    seed_previous_dotnet_install

    run_install_latest_dotnet FAKE_DOTNET_LIST_NOTHING=1
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"does not list the 10.0.100-bats SDK"* ]]
    assert_failed_run_left_previous_install
    refute_fake_called '^sudo mv -T '
}

@test "install-latest-dotnet stops before downloading when there is not enough free space" {
    seed_previous_dotnet_install

    run_install_latest_dotnet FAKE_DF_AVAILABLE_KB=1024
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Only 1 MB free on ${DOTNET_TEST_WORK_ROOT}"* ]]
    refute_fake_called '^curl '
    refute_fake_called '^sudo mkdir '
    assert_previous_dotnet_install_live
    work_root_has_no_work_dir
}

@test "install-latest-dotnet needs room for both the download and the install when they share a filesystem" {
    seed_previous_dotnet_install

    run_install_latest_dotnet FAKE_DF_AVAILABLE_KB=4194304
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Only 4096 MB free on ${DOTNET_TEST_INSTALL_ROOT}; installing the SDKs needs 5120 MB"* ]]
    refute_fake_called '^curl '
    assert_previous_dotnet_install_live
}

@test "install-latest-dotnet treats paths with no UUID on different devices as separate filesystems even when df names the same source" {
    seed_previous_dotnet_install

    run_install_latest_dotnet FAKE_DF_AVAILABLE_KB=4194304 FAKE_STAT_WORK_ROOT_DEVICE=999999 FAKE_FINDMNT_UUID=
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"MB free on"* ]]
    [ "$(readlink "${DOTNET_TEST_INSTALL_ROOT}/dotnet")" = "${DOTNET_TEST_NEW_INSTALL}" ]
}

@test "install-latest-dotnet falls back to the device id when findmnt fails" {
    seed_previous_dotnet_install

    run_install_latest_dotnet FAKE_DF_AVAILABLE_KB=4194304 FAKE_STAT_WORK_ROOT_DEVICE=999999 FAKE_FINDMNT_FAIL=1
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"MB free on"* ]]
    [ "$(readlink "${DOTNET_TEST_INSTALL_ROOT}/dotnet")" = "${DOTNET_TEST_NEW_INSTALL}" ]
}

@test "install-latest-dotnet treats paths with one UUID on different devices as one filesystem, as btrfs subvolumes are" {
    seed_previous_dotnet_install

    run_install_latest_dotnet FAKE_DF_AVAILABLE_KB=4194304 FAKE_STAT_WORK_ROOT_DEVICE=999999 FAKE_FINDMNT_UUID=11111111-2222-3333-4444-555555555555
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Only 4096 MB free on ${DOTNET_TEST_INSTALL_ROOT}; installing the SDKs needs 5120 MB"* ]]
    refute_fake_called '^curl '
    assert_previous_dotnet_install_live
}

@test "the install-latest-dotnet fake mktemp creates nothing outside the test's work root" {
    setup_dotnet_install_fakes
    mkdir "${BATS_TEST_TMPDIR}/elsewhere"

    run mktemp -d "${BATS_TEST_TMPDIR}/elsewhere/dotnet-install.XXXXXXXX"

    [ "${status}" -eq 1 ]
    [[ "${output}" == *"fake mktemp: refusing"* ]]
    [ -z "$(ls -A "${BATS_TEST_TMPDIR}/elsewhere")" ]

    run mktemp -d "${DOTNET_TEST_WORK_ROOT}/dotnet-install.XXXXXXXX"

    [ "${status}" -eq 0 ]
    [ -d "${output}" ]
}

@test "install-latest-dotnet keeps one run lock for every account beside the install, opened read-only" {
    # shellcheck disable=SC2016 # literal $ in the script source, not a shell expansion
    grep -qxF 'LOCK_FILE="$DOTNET_INSTALL_ROOT/dotnet-install.lock"' "${INSTALL_LATEST_DOTNET}"
    # shellcheck disable=SC2016 # literal $ in the script source, not a shell expansion
    grep -qxF 'exec 9<"$LOCK_FILE" || die "Could not open $LOCK_FILE"' "${INSTALL_LATEST_DOTNET}"
    # Never opened for writing, so a lock file owned by another account
    # cannot stop a run.
    run ! grep -E '^[^#]*9>' "${INSTALL_LATEST_DOTNET}"
}

@test "install-latest-dotnet creates a world-readable run lock beside the install when there is none" {
    seed_previous_dotnet_install

    run_install_latest_dotnet

    [ "${status}" -eq 0 ]
    assert_fake_called "^sudo touch ${DOTNET_TEST_LOCK_FILE}$"
    assert_fake_called "^sudo chmod 0644 ${DOTNET_TEST_LOCK_FILE}$"
    [ "$(stat -c '%a' "${DOTNET_TEST_LOCK_FILE}")" = 644 ]
}

@test "install-latest-dotnet keeps the run lock when a run fails" {
    seed_previous_dotnet_install

    run_install_latest_dotnet FAKE_CURL_FAIL_DOWNLOAD=1

    [ "${status}" -eq 1 ]
    [ -f "${DOTNET_TEST_LOCK_FILE}" ]
}

@test "install-latest-dotnet runs when XDG_RUNTIME_DIR is not set" {
    seed_previous_dotnet_install

    run_install_latest_dotnet XDG_RUNTIME_DIR=

    [ "${status}" -eq 0 ]
    [ "$(readlink "${DOTNET_TEST_INSTALL_ROOT}/dotnet")" = "${DOTNET_TEST_NEW_INSTALL}" ]
}

@test "install-latest-dotnet runs while the run lock belongs to another account" {
    seed_previous_dotnet_install
    # Stands in for the lock a run under sudo, or from another account, made:
    # readable by this account but not writable by it.
    touch "${DOTNET_TEST_LOCK_FILE}"
    chmod 0444 "${DOTNET_TEST_LOCK_FILE}"

    run_install_latest_dotnet

    [ "${status}" -eq 0 ]
    [ "$(readlink "${DOTNET_TEST_INSTALL_ROOT}/dotnet")" = "${DOTNET_TEST_NEW_INSTALL}" ]
    refute_fake_called "^sudo touch ${DOTNET_TEST_LOCK_FILE}$"
}

# Succeeds when a run that stopped at the run lock left the install
# seed_previous_dotnet_install made live, and never downloaded, made an install
# folder or a work folder, or switched.
assert_stopped_at_run_lock() {
    refute_fake_called '^curl '
    refute_fake_called '^sudo mkdir '
    refute_fake_called '^sudo mv -T '
    assert_failed_run_left_previous_install
}

@test "install-latest-dotnet stops without installing anything when it cannot create the run lock" {
    seed_previous_dotnet_install

    run_install_latest_dotnet FAKE_SUDO_FAIL='^touch .*/dotnet-install\.lock$'

    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not create ${DOTNET_TEST_LOCK_FILE}"* ]]
    assert_stopped_at_run_lock
}

@test "install-latest-dotnet stops without installing anything when it cannot open the run lock" {
    seed_previous_dotnet_install
    # touch and chmod report success but create nothing, so the lock the
    # script thinks it made is missing when it opens it, whatever uid runs
    # the test.
    setup_fake_bin touch chmod

    run_install_latest_dotnet

    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not open ${DOTNET_TEST_LOCK_FILE}"* ]]
    assert_fake_called "^sudo chmod 0644 ${DOTNET_TEST_LOCK_FILE}$"
    assert_stopped_at_run_lock
}

@test "install-latest-dotnet stops without touching anything while another run holds the lock" {
    seed_previous_dotnet_install
    # A switch link a running install has just made, which this run must not
    # take for one of its own.
    ln -s "${DOTNET_TEST_PREVIOUS_INSTALL}" "${DOTNET_TEST_INSTALL_ROOT}/dotnet.tmp-link"

    exec 8> "${DOTNET_TEST_LOCK_FILE}"
    flock -n 8
    run_install_latest_dotnet
    exec 8>&-

    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Another install-latest-dotnet run holds"* ]]
    refute_fake_called '^curl '
    refute_fake_called '^sudo '
    [ -L "${DOTNET_TEST_INSTALL_ROOT}/dotnet.tmp-link" ]
    assert_previous_dotnet_install_live
}


# The NuGet cache folders clear_nuget_caches removes when no NUGET_PACKAGES,
# XDG_CACHE_HOME or XDG_DATA_HOME is set.
nuget_test_cache_dirs() {
    printf '%s\n' "${HOME}/.cache/NuGetPackages" "${HOME}/.nuget/packages" \
        "${HOME}/.local/share/NuGet/http-cache" "${HOME}/.local/share/NuGet/v3-cache"
}

# Seeds each NuGet cache folder holding a package, plus the user-wide
# NuGet.Config and files beside the caches that must survive a run: the rest
# of ~/.nuget, ~/.cache and the NuGet data folder. The fake live dotnet's
# "nuget locals all --clear" removes nothing, so its plugins cache is kept too.
seed_nuget_caches() {
    local cache_dir
    while read -r cache_dir; do
        mkdir -p "${cache_dir}/some.package"
        echo cached > "${cache_dir}/some.package/file"
    done < <(nuget_test_cache_dirs)
    mkdir -p "${HOME}/.nuget/NuGet" "${HOME}/.local/share/NuGet/plugins-cache"
    echo config > "${HOME}/.nuget/NuGet/NuGet.Config"
    echo keep > "${HOME}/.nuget/keep"
    echo keep > "${HOME}/.cache/keep"
    echo keep > "${HOME}/.local/share/NuGet/plugins-cache/keep"
}

# Succeeds when every folder nuget_test_cache_dirs names is gone.
assert_nuget_caches_cleared() {
    local cache_dir
    while read -r cache_dir; do
        [ ! -e "${cache_dir}" ] || return 1
    done < <(nuget_test_cache_dirs)
}

# Succeeds when every folder seed_nuget_caches made still holds its package.
assert_nuget_caches_kept() {
    local cache_dir
    while read -r cache_dir; do
        [ -f "${cache_dir}/some.package/file" ] || return 1
    done < <(nuget_test_cache_dirs)
}

# Succeeds when everything seed_nuget_caches made outside the caches survived.
assert_nuget_config_kept() {
    [ "$(cat "${HOME}/.nuget/NuGet/NuGet.Config")" = config ]
    [ -f "${HOME}/.nuget/keep" ]
    [ -f "${HOME}/.cache/keep" ]
    [ -f "${HOME}/.local/share/NuGet/plugins-cache/keep" ]
}

# As seed_previous_dotnet_install, with a dotnet in the previous install, so
# the live path has one to run. It answers "nuget locals <cache> --list" as
# NuGet does, naming $NUGET_PACKAGES (or NuGet's default) as the global
# packages folder, and logs every call with the DOTNET_ROOT it saw and whether
# the run lock (fd 9) was passed on to it. "all --clear" removes nothing, so the
# folders a run removes are removed by the script, and fails when
# $FAKE_DOTNET_NUGET_CLEAR_FAIL is set.
seed_previous_dotnet_install_with_nuget() {
    seed_previous_dotnet_install
    write_fake_script "${DOTNET_TEST_INSTALL_ROOT}/${DOTNET_TEST_PREVIOUS_INSTALL}/dotnet" previous-dotnet <<'FAKE'
#!/bin/sh
fd9=closed
[ ! -e "/proc/$$/fd/9" ] || fd9=open
printf 'previous-dotnet %s DOTNET_ROOT=%s fd9=%s\n' "$*" "${DOTNET_ROOT-unset}" "${fd9}" >> "${FAKE_BIN_LOG}"
case "$1 $2 $3 $4" in
    "nuget locals global-packages --list")
        printf 'global-packages: %s/\n' "${NUGET_PACKAGES:-${HOME}/.nuget/packages}"
        ;;
    "nuget locals http-cache --list")
        printf 'http-cache: %s\n' "${XDG_DATA_HOME:-${HOME}/.local/share}/NuGet/http-cache"
        ;;
    "nuget locals "*" --clear")
        [ -z "${FAKE_DOTNET_NUGET_CLEAR_FAIL:-}" ] || exit 1
        ;;
esac
exit 0
FAKE
}

@test "install-latest-dotnet clears the NuGet caches after taking the run lock and before checking free space" {
    lock_line="$(first_line_matching '^flock -n 9 ')"
    clear_line="$(first_line_matching '^clear_nuget_caches$')"
    space_line="$(first_line_matching '^require_free_space$')"

    [ -n "${lock_line}" ]
    [ -n "${clear_line}" ]
    [ -n "${space_line}" ]
    [ "${lock_line}" -lt "${clear_line}" ]
    [ "${clear_line}" -lt "${space_line}" ]
    [ "$(grep -c '^clear_nuget_caches$' "${INSTALL_LATEST_DOTNET}")" -eq 1 ]
}

@test "install-latest-dotnet clears the NuGet caches without sudo" {
    run ! grep -qE 'sudo .*(rm|nuget).*(NUGET|nuget|cache_dir)' "${INSTALL_LATEST_DOTNET}"
}

@test "install-latest-dotnet removes the NuGet caches but keeps NuGet.Config on a first install with no dotnet" {
    setup_dotnet_install_fakes
    seed_nuget_caches

    run_install_latest_dotnet

    [ "${status}" -eq 0 ]
    assert_nuget_caches_cleared
    assert_nuget_config_kept
    [ "$(readlink "${DOTNET_TEST_INSTALL_ROOT}/dotnet")" = "${DOTNET_TEST_NEW_INSTALL}" ]
    refute_fake_called 'nuget locals'
}

@test "install-latest-dotnet removes the global packages folder NUGET_PACKAGES names, as well as the defaults" {
    seed_previous_dotnet_install
    seed_nuget_caches
    mkdir -p "${HOME}/custom/packages/some.package"
    echo keep > "${HOME}/custom/keep"

    run_install_latest_dotnet NUGET_PACKAGES="${HOME}/custom/packages"

    [ "${status}" -eq 0 ]
    [ ! -e "${HOME}/custom/packages" ]
    [ -f "${HOME}/custom/keep" ]
    assert_nuget_caches_cleared
    assert_nuget_config_kept
}

@test "install-latest-dotnet removes the NuGet caches under XDG_CACHE_HOME and XDG_DATA_HOME" {
    seed_previous_dotnet_install
    mkdir -p "${HOME}/xdg-cache/NuGetPackages/p" "${HOME}/xdg-data/NuGet/http-cache/p" "${HOME}/xdg-data/NuGet/v3-cache/p"

    run_install_latest_dotnet XDG_CACHE_HOME="${HOME}/xdg-cache" XDG_DATA_HOME="${HOME}/xdg-data"

    [ "${status}" -eq 0 ]
    [ ! -e "${HOME}/xdg-cache/NuGetPackages" ]
    [ ! -e "${HOME}/xdg-data/NuGet/http-cache" ]
    [ ! -e "${HOME}/xdg-data/NuGet/v3-cache" ]
    [ -d "${HOME}/xdg-data/NuGet" ]
}

@test "install-latest-dotnet treats an empty NUGET_PACKAGES as unset, as NuGet does" {
    seed_previous_dotnet_install
    seed_nuget_caches

    run_install_latest_dotnet NUGET_PACKAGES=

    [ "${status}" -eq 0 ]
    assert_nuget_caches_cleared
    assert_nuget_config_kept
}

@test "install-latest-dotnet clears every NuGet cache with the live dotnet once the folders it reports pass the guard, then removes the folders" {
    seed_previous_dotnet_install_with_nuget
    seed_nuget_caches

    run_install_latest_dotnet

    [ "${status}" -eq 0 ]
    assert_fake_called '^previous-dotnet nuget locals global-packages --list DOTNET_ROOT=unset fd9=closed$'
    assert_fake_called '^previous-dotnet nuget locals http-cache --list DOTNET_ROOT=unset fd9=closed$'
    assert_fake_called '^previous-dotnet nuget locals all --clear DOTNET_ROOT=unset fd9=closed$'
    [ "$(grep -c 'nuget locals all --clear' "${FAKE_BIN_LOG}")" -eq 1 ]
    # One clear of everything, not one per cache.
    refute_fake_called 'nuget locals (global-packages|http-cache|temp|plugins-cache) --clear'
    refute_fake_called 'fd9=open'
    [[ "${output}" != *"Not clearing the NuGet caches with"* ]]
    assert_nuget_caches_cleared
    assert_nuget_config_kept
    # The dotnet the tar fake makes logs as plain "dotnet", so this is the
    # only one that ran nuget locals.
    refute_fake_called '^dotnet nuget '
}

@test "install-latest-dotnet still removes the NuGet cache folders and installs when the live dotnet cannot clear them" {
    seed_previous_dotnet_install_with_nuget
    seed_nuget_caches

    run_install_latest_dotnet FAKE_DOTNET_NUGET_CLEAR_FAIL=1

    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Could not clear the NuGet caches with ${DOTNET_TEST_INSTALL_ROOT}/dotnet/dotnet"* ]]
    assert_fake_called 'nuget locals all --clear'
    assert_nuget_caches_cleared
    assert_nuget_config_kept
    [ "$(readlink "${DOTNET_TEST_INSTALL_ROOT}/dotnet")" = "${DOTNET_TEST_NEW_INSTALL}" ]
}

@test "install-latest-dotnet warns and carries on installing when a NuGet cache cannot be removed" {
    setup_dotnet_install_fakes
    fake_failing_tools rm
    seed_nuget_caches
    packages="$(realpath -m "${HOME}/.nuget/packages")"

    run_install_latest_dotnet FAKE_TOOL_FAIL="^rm -rf -- ${packages}$"

    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Could not remove the NuGet cache ${packages}"* ]]
    [ -f "${packages}/some.package/file" ]
    [ ! -e "${HOME}/.cache/NuGetPackages" ]
    [ ! -e "${HOME}/.local/share/NuGet/http-cache" ]
    [ ! -e "${HOME}/.local/share/NuGet/v3-cache" ]
    [ "$(readlink "${DOTNET_TEST_INSTALL_ROOT}/dotnet")" = "${DOTNET_TEST_NEW_INSTALL}" ]
    refute_fake_called '^sudo rm -rf -- '
}

@test "install-latest-dotnet refuses a NUGET_PACKAGES of /, HOME, outside HOME, a relative path or a folder holding NuGet.Config" {
    local outside="${BATS_TEST_TMPDIR}/outside"
    local value
    for value in / "${HOME}" "${HOME}/" "${HOME}/." "${HOME}/../outside" "${outside}" \
        "${HOME}/.nuget" "${HOME}/.nuget/NuGet" "${HOME}/.nuget/NuGet/packages" relative/packages; do
        rm -rf "${DOTNET_TEST_INSTALL_ROOT:-${BATS_TEST_TMPDIR}/share}"
        seed_previous_dotnet_install_with_nuget
        seed_nuget_caches
        mkdir -p "${outside}/some.package"
        echo keep > "${HOME}/keep"

        # Stops at the free-space check, just after the caches are cleared,
        # as the rest of the install has nothing to show here and a whole
        # run for each value would make this file too slow.
        run_install_latest_dotnet NUGET_PACKAGES="${value}" FAKE_DF_AVAILABLE_KB=1024

        [ "${status}" -eq 1 ]
        [[ "${output}" == *"Only 1 MB free on "* ]]
        [[ "${output}" == *"Not clearing the NuGet cache ${value}"* ]]
        [ -d "${outside}/some.package" ]
        [ -f "${HOME}/keep" ]
        assert_nuget_config_kept
        # NuGet would have emptied it too, so the live dotnet is not asked
        # to clear anything.
        [[ "${output}" == *"Not clearing the NuGet caches with "* ]]
        refute_fake_called 'nuget locals [a-z-]+ --clear'
        # The other caches still go.
        [ ! -e "${HOME}/.nuget/packages" ]
        [ ! -e "${HOME}/.local/share/NuGet/http-cache" ]
    done
}

@test "install-latest-dotnet refuses an XDG_CACHE_HOME or XDG_DATA_HOME outside HOME" {
    seed_previous_dotnet_install_with_nuget
    outside="${BATS_TEST_TMPDIR}/outside"
    mkdir -p "${outside}/NuGetPackages/p" "${outside}/NuGet/http-cache/p" "${outside}/NuGet/v3-cache/p"

    run_install_latest_dotnet XDG_CACHE_HOME="${outside}" XDG_DATA_HOME="${outside}"

    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Not clearing the NuGet cache ${outside}/NuGetPackages: it is outside"* ]]
    [[ "${output}" == *"Not clearing the NuGet cache ${outside}/NuGet/http-cache: it is outside"* ]]
    [[ "${output}" == *"Not clearing the NuGet cache ${outside}/NuGet/v3-cache: it is outside"* ]]
    [ -d "${outside}/NuGetPackages/p" ]
    [ -d "${outside}/NuGet/http-cache/p" ]
    [ -d "${outside}/NuGet/v3-cache/p" ]
    [[ "${output}" == *"Not clearing the NuGet caches with "* ]]
    refute_fake_called 'nuget locals [a-z-]+ --clear'
}

@test "install-latest-dotnet clears no NuGet cache when HOME is empty or /" {
    local value
    for value in "" /; do
        rm -rf "${DOTNET_TEST_INSTALL_ROOT:-${BATS_TEST_TMPDIR}/share}"
        seed_previous_dotnet_install_with_nuget

        # Stops at the free-space check, just after the caches are cleared:
        # see the test above.
        run_install_latest_dotnet HOME="${value}" FAKE_DF_AVAILABLE_KB=1024

        [ "${status}" -eq 1 ]
        [[ "${output}" == *"Only 1 MB free on "* ]]
        [[ "${output}" == *"is not a folder of its own"* ]]
        [[ "${output}" != *"Removing the NuGet cache"* ]]
        refute_fake_called 'nuget locals [a-z-]+ --clear'
    done
}

@test "install-latest-dotnet clears no NuGet cache while another run holds the lock" {
    seed_previous_dotnet_install_with_nuget
    seed_nuget_caches

    exec 8> "${DOTNET_TEST_LOCK_FILE}"
    flock -n 8
    run_install_latest_dotnet
    exec 8>&-

    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Another install-latest-dotnet run holds"* ]]
    assert_nuget_caches_kept
    assert_nuget_config_kept
    refute_fake_called 'nuget locals'
}

@test "install-latest-dotnet clears the NuGet caches before the free-space check and any download" {
    seed_previous_dotnet_install_with_nuget
    seed_nuget_caches

    # Stops at the free-space check, so the caches can only be gone if they
    # were cleared before it.
    run_install_latest_dotnet FAKE_DF_AVAILABLE_KB=1024

    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Only 1 MB free on ${DOTNET_TEST_WORK_ROOT}"* ]]
    assert_nuget_caches_cleared
    assert_nuget_config_kept
    assert_fake_called 'nuget locals all --clear'
    refute_fake_called '^curl '
}

@test "install-latest-dotnet clears the NuGet caches with the live dotnet before it downloads" {
    seed_previous_dotnet_install_with_nuget

    run_install_latest_dotnet

    [ "${status}" -eq 0 ]
    clear_line="$(log_line_of '^previous-dotnet nuget locals all --clear ')"
    curl_line="$(log_line_of '^curl ')"
    [ -n "${clear_line}" ]
    [ -n "${curl_line}" ]
    [ "${clear_line}" -lt "${curl_line}" ]
}

@test "install-latest-dotnet skips the live dotnet's clear of every NuGet cache when NUGET_PACKAGES is refused, and still removes the other folders" {
    seed_previous_dotnet_install_with_nuget
    seed_nuget_caches
    outside="${BATS_TEST_TMPDIR}/outside"
    mkdir -p "${outside}/packages/some.package"

    run_install_latest_dotnet NUGET_PACKAGES="${outside}/packages"

    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Not clearing the NuGet cache ${outside}/packages"* ]]
    [[ "${output}" == *"Not clearing the NuGet caches with ${DOTNET_TEST_INSTALL_ROOT}/dotnet/dotnet"* ]]
    assert_fake_called 'nuget locals global-packages --list'
    refute_fake_called 'nuget locals all --clear'
    refute_fake_called 'nuget locals [a-z-]+ --clear'
    [ -d "${outside}/packages/some.package" ]
    assert_nuget_caches_cleared
    assert_nuget_config_kept
    [ "$(readlink "${DOTNET_TEST_INSTALL_ROOT}/dotnet")" = "${DOTNET_TEST_NEW_INSTALL}" ]
}
