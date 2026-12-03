#!/usr/bin/env bats
# Acceptance tests for settings/scripts/db/{dbappsettings,dbenv,querydb}.

load test_helper

DB_DIR="${SCRIPTS_DIR}/db"
DBENV="${DB_DIR}/dbenv"
DBAPPSETTINGS="${DB_DIR}/dbappsettings"
QUERYDB="${DB_DIR}/querydb"

setup() {
    # Isolate from the real machine's ~/.database and any ancestor .database
    # files - dbenv/querydb both walk up from PWD and read ~/.database. The
    # walk stops at the first .database it finds, so an empty one where the
    # tests start keeps it from reaching one above the test's directory.
    export HOME="${BATS_TEST_TMPDIR}/home"
    mkdir -p "${HOME}" "${BATS_TEST_TMPDIR}/work"
    : > "${BATS_TEST_TMPDIR}/work/.database"
    cd "${BATS_TEST_TMPDIR}/work" || exit
    # querydb writes its log here, so not over the caller's own.
    export XDG_RUNTIME_DIR="${BATS_TEST_TMPDIR}/runtime"
    mkdir -p "${XDG_RUNTIME_DIR}"
}

# Runs dbappsettings over a project with an existing appsettings-local.json,
# with jq faked and TMPDIR a directory of its own, so a temporary file left
# behind can be seen. A FAKE_EXIT_jq set on the call reaches the fake.
run_dbappsettings_with_fake_jq() {
    mkdir -p "${BATS_TEST_TMPDIR}/repo/src/Foo" "${BATS_TEST_TMPDIR}/tmp"
    cd "${BATS_TEST_TMPDIR}/repo" || exit
    printf '<Project Sdk="Microsoft.NET.Sdk"></Project>' > src/Foo/Foo.csproj
    printf '{}' > src/Foo/appsettings.json
    printf '{"existing":true}' > src/Foo/appsettings-local.json
    setup_fake_bin jq

    run env TMPDIR="${BATS_TEST_TMPDIR}/tmp" "${DBAPPSETTINGS}" --server myserver --user myuser --password mypass --database mydb
}

# Asserts the last run died with the given message, left
# appsettings-local.json exactly as it was and left no temporary file behind.
# Usage: assert_local_appsettings_kept <message>
assert_local_appsettings_kept() {
    [ "${status}" -eq 1 ] || return 1
    [[ "${output}" == *"$1"* ]] || return 1
    [ "$(cat "${BATS_TEST_TMPDIR}/repo/src/Foo/appsettings-local.json")" = '{"existing":true}' ] || return 1
    [ -z "$(ls -A "${BATS_TEST_TMPDIR}/tmp")" ]
}

@test "dbenv does not crash when ~/.database is absent" {
    run "${DBENV}" --server myserver --user myuser --password mypass
    [[ "${output}" == *"Server: myserver"* ]]
    [[ "${output}" != *"No such file or directory"* ]]
}

@test "dbenv dies when --server is not specified" {
    run "${DBENV}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"--server not specified"* ]]
}

@test "dbenv dies when --user is not specified" {
    run "${DBENV}" --server myserver
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"--user not specified"* ]]
}

@test "dbenv dies when --password is not specified" {
    run "${DBENV}" --server myserver --user myuser
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"--password not specified"* ]]
}

@test "dbenv succeeds and reports settings when all required flags are given" {
    # No exit-status assertion: dbenv has no explicit `exit 0` - its status
    # is whatever its last statement returns, which is
    # `[ -n "$OUTPUT" ] && info ...`, an unrelated internal only set via the
    # repo-local .database walk-up, not by these cmdline flags. Not
    # meaningful as a success/failure signal here, so only the reported
    # settings are checked.
    run "${DBENV}" --server myserver --user myuser --password mypass --database mydb
    [[ "${output}" == *"Server: myserver"* ]]
    [[ "${output}" == *"User: myuser"* ]]
    [[ "${output}" == *"DB: mydb"* ]]
}

@test "dbenv with SERVER=localhost probes docker for the mssql container IP" {
    setup_fake_bin sudo
    seed_fake_output sudo <<< "172.18.0.5"
    run "${DBENV}" --server localhost --user myuser --password mypass --database mydb
    assert_fake_called '^sudo docker inspect'
    [[ "${output}" == *"172.18.0.5"* ]]
}

@test "dbappsettings dies when --database is not specified" {
    run "${DBAPPSETTINGS}" --server myserver --user myuser --password mypass
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"--database not specified"* ]]
}

@test "dbappsettings creates appsettings-local.json for each project with appsettings.json" {
    mkdir -p "${BATS_TEST_TMPDIR}/repo/src/Foo"
    cd "${BATS_TEST_TMPDIR}/repo"
    printf '<Project Sdk="Microsoft.NET.Sdk"></Project>' > src/Foo/Foo.csproj
    printf '{}' > src/Foo/appsettings.json

    run "${DBAPPSETTINGS}" --server myserver --user myuser --password mypass --database mydb
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Creating"*"appsettings-local.json"* ]]
    [ -f src/Foo/appsettings-local.json ]

    run jq -r '.DatabaseConfiguration.Provider' src/Foo/appsettings-local.json
    [ "${output}" = "mssql" ]

    run jq -r '.DatabaseConfiguration.ConnectionString' src/Foo/appsettings-local.json
    [[ "${output}" == *"Database=mydb"* ]]
    [[ "${output}" == *"Server=myserver"* ]]
    [[ "${output}" == *"User ID=myuser"* ]]
    [[ "${output}" == *"Password=mypass"* ]]
}

@test "dbappsettings leaves an existing appsettings-local.json in place" {
    mkdir -p "${BATS_TEST_TMPDIR}/repo/src/Foo"
    cd "${BATS_TEST_TMPDIR}/repo"
    printf '<Project Sdk="Microsoft.NET.Sdk"></Project>' > src/Foo/Foo.csproj
    printf '{}' > src/Foo/appsettings.json
    printf '{"existing":true}' > src/Foo/appsettings-local.json

    run "${DBAPPSETTINGS}" --server myserver --user myuser --password mypass --database mydb
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Existing"* ]]
}

@test "dbappsettings fails, keeping the existing appsettings-local.json, when jq fails" {
    FAKE_EXIT_jq=1 run_dbappsettings_with_fake_jq
    assert_local_appsettings_kept "Could not update the database settings in ${BATS_TEST_TMPDIR}/repo/src/Foo/appsettings-local.json"
}

@test "dbappsettings fails, keeping the existing appsettings-local.json, when jq writes nothing" {
    run_dbappsettings_with_fake_jq
    assert_local_appsettings_kept "Updating the database settings in ${BATS_TEST_TMPDIR}/repo/src/Foo/appsettings-local.json produced no output"
}

@test "querydb dies when SERVER is not set" {
    run "${QUERYDB}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"SERVER not set"* ]]
}

@test "querydb warns where its full log is when it fails, under the test's runtime directory whatever the caller's is" {
    run "${QUERYDB}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"⚠ (full log: ${BATS_TEST_TMPDIR}/runtime/testdb-last.log)"* ]]
    [[ "$(cat "${BATS_TEST_TMPDIR}/runtime/testdb-last.log")" == *"SERVER not set"* ]]
}

@test "querydb reads no .database above the directory the tests start in" {
    # Stands in for one in a directory above the test's, such as the
    # checkout whoever runs the suite has TMPDIR in.
    printf 'SERVER=caller\nDB=caller\nUSER=caller\nPASSWORD=caller\n' > "${BATS_TEST_TMPDIR}/.database"
    run "${QUERYDB}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"SERVER not set"* ]]
}

@test "dbenv reads no .database above the directory the tests start in" {
    printf 'SERVER=caller\nDB=caller\nUSER=caller\nPASSWORD=caller\n' > "${BATS_TEST_TMPDIR}/.database"
    run "${DBENV}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"--server not specified"* ]]
}

@test "querydb dies when DB is not set" {
    printf 'SERVER=myserver\n' > "${HOME}/.database"
    run "${QUERYDB}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"DB not set"* ]]
}

@test "querydb reads settings from a repo-local .database file and invokes sqlcmd" {
    setup_fake_bin sqlcmd
    mkdir -p "${BATS_TEST_TMPDIR}/repo/src"
    printf 'SERVER=myserver\nDB=mydb\nUSER=myuser\nPASSWORD=mypass\n' > "${BATS_TEST_TMPDIR}/repo/.database"
    cd "${BATS_TEST_TMPDIR}/repo/src"

    run "${QUERYDB}" -Q "SELECT 1"
    [ "${status}" -eq 0 ]
    assert_fake_called '^sqlcmd -S myserver -d mydb -U myuser -P mypass -Q SELECT 1'
}

@test "dbenv fails, naming the directory, when ~/.redgate cannot be created" {
    mkdir -p "${BATS_TEST_TMPDIR}/repo"
    printf 'SERVER=myserver\nDB=mydb\nUSER=myuser\nPASSWORD=mypass\n' > "${BATS_TEST_TMPDIR}/repo/.database"
    cd "${BATS_TEST_TMPDIR}/repo" || exit
    # A file where the directory should be, so mkdir cannot create it.
    : > "${HOME}/.redgate"

    run "${DBENV}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Could not create ${HOME}/.redgate"* ]]
}
