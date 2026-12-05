#!/bin/sh
# Runs only the bats files that cover the paths changed on this branch, so a
# change to one script does not wait on the whole suite. Changed paths are
# the branch's commits since it left the base, plus staged, unstaged and
# untracked files; paths given on the command line are used instead. A path
# the map below does not know, or one every suite loads (lib/common,
# test/test_helper.bash), runs the full suite; a documentation-only change
# runs nothing. CI always runs the full suite, so a gap in the map can only
# make a local run too narrow, never let a failure through.
#
# Usage: test/run-affected.sh [--list] [--base <ref>] [<path> ...]
#   --list        print the bats files that would run, one per line, and exit
#   --base <ref>  compare the branch with <ref> (default origin/main)

SCRIPTDIR="$(dirname "$(readlink -f "$0")")"
BASEDIR="$(dirname "$SCRIPTDIR")"

# shellcheck source=../lib/common disable=SC1091
. "$BASEDIR/lib/common"

LIST_ONLY=0
BASE_REF="origin/main"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --list)
            LIST_ONLY=1
            shift
            ;;
        --base)
            [ "$#" -ge 2 ] || die "--base needs a ref"
            BASE_REF="$2"
            shift 2
            ;;
        --)
            shift
            break
            ;;
        -*) die "Unknown option: $1 (usage: test/run-affected.sh [--list] [--base <ref>] [<path> ...])" ;;
        *) break ;;
    esac
done

# Space-separated bats file names (without test/ and .bats), each once.
SELECTED=""
RUN_ALL=0
# Suites that share test/linux_helper.bash.
LINUX_SUITES="linux linux-dev-update linux-dev-update-publish linux-dev-install"

select_suites() {
    for SUITE in "$@"; do
        case " $SELECTED " in
            *" $SUITE "*) ;;
            *) SELECTED="$SELECTED $SUITE" ;;
        esac
    done
}

# Adds the suites that cover one changed path, relative to the repo root.
# Usage: map_path <path>
map_path() {
    # shellcheck disable=SC2086 # LINUX_SUITES is a list of plain names.
    case "$1" in
        # Documentation only: nothing runs it.
        ai/* | .ai-instructions | CHANGELOG.md | CONTRIBUTING.md | COVERAGE.md | README.md | SECURITY.md) ;;

        # Loaded by every suite, or decides how CI runs them.
        lib/common | test/test_helper.bash | .github/workflows/test-shell-scripts.yml) RUN_ALL=1 ;;

        test/linux_helper.bash) select_suites $LINUX_SUITES ;;
        test/run-affected.sh) select_suites run-affected ;;
        test/*.bats)
            TEST_NAME="${1#test/}"
            # A deleted suite has nothing left to run.
            [ -f "$BASEDIR/$1" ] && select_suites "${TEST_NAME%.bats}"
            ;;

        # Every script under settings/scripts/ is also deployed by
        # install.d/dev-scripts, which dev-scripts.bats runs for real.
        settings/scripts/db/*) select_suites db dev-scripts ;;
        settings/scripts/development/*) select_suites development dev-scripts ;;
        # install-latest-dotnet and uninstall-dotnet are run by the .NET
        # environment suite; dev-update and dev-install copy and run the
        # dotnet tool scripts.
        settings/scripts/general/*) select_suites general general-install-latest-dotnet dotnet-environment linux-dev-update linux-dev-install dev-scripts ;;
        settings/scripts/git/*) select_suites git dev-scripts ;;
        settings/scripts/linux/*) select_suites $LINUX_SUITES units install-steps dev-scripts ;;
        settings/scripts/*) select_suites dev-scripts ;;

        settings/dotnet-env/* | lib/dotnet-environment | install.d/dotnet-environment) select_suites dotnet-environment general-install-latest-dotnet dev-scripts install install-steps ;;
        settings/bash.bashrc.d/*) select_suites shell-environment units test-helper ;;
        settings/shell-env/* | settings/user-tmpfiles.d/*) select_suites shell-environment ;;
        # Deployed by the other install.d/ steps.
        settings/*) select_suites install-steps ;;

        install.d/dev-scripts | install.d/git-environment) select_suites dev-scripts install install-steps ;;
        install.d/configure-pacman) select_suites pacman install install-steps ;;
        install.d/shell-environment) select_suites shell-environment install install-steps ;;
        # install.bats checks the step list; install-steps.bats runs the steps
        # and checks every line under install, install.d/, units/ and lib/.
        install | install.d/*) select_suites install install-steps ;;

        units/dev-update/*) select_suites units linux-dev-install install-steps ;;
        units/*) select_suites units install-steps ;;

        hooks/networkmanager/*) select_suites network-manager-hooks install-steps ;;
        hooks/*) select_suites install-steps ;;

        .github/actions/report-bats-results/*) select_suites report-bats-results ;;

        # Not known to the map: run everything rather than guess.
        *) RUN_ALL=1 ;;
    esac
}

# Maps each path in a file of NUL-separated paths. A path holding a newline
# is split by tr, so its pieces are paths the map does not know and the full
# suite runs.
# Usage: map_paths_in <file>
map_paths_in() {
    while IFS= read -r CHANGED_PATH; do
        [ -n "$CHANGED_PATH" ] || continue
        map_path "$CHANGED_PATH"
    done <<PATHS_EOF
$(tr '\0' '\n' < "$1")
PATHS_EOF
}

if [ "$#" -gt 0 ]; then
    for CHANGED_PATH in "$@"; do
        map_path "$CHANGED_PATH"
    done
else
    git -C "$BASEDIR" rev-parse --verify --quiet "${BASE_REF}^{commit}" > /dev/null || die "Cannot find the base ref ${BASE_REF}; fetch it or pass --base <ref>"

    remove_changed_file() {
        rm -f "$CHANGED_FILE"
    }

    CHANGED_FILE="$(mktemp)" || die "Failed to create a temporary file"
    # shellcheck disable=SC2034
    DIE_CLEANUP=remove_changed_file

    git -C "$BASEDIR" diff --name-only -z "${BASE_REF}...HEAD" > "$CHANGED_FILE" || die "Failed to list the paths changed since ${BASE_REF}"
    map_paths_in "$CHANGED_FILE"
    git -C "$BASEDIR" diff --name-only -z HEAD > "$CHANGED_FILE" || die "Failed to list the staged and unstaged changes"
    map_paths_in "$CHANGED_FILE"
    git -C "$BASEDIR" ls-files --others --exclude-standard -z > "$CHANGED_FILE" || die "Failed to list the untracked files"
    map_paths_in "$CHANGED_FILE"

    # Read by die in lib/common, which shellcheck does not follow.
    # shellcheck disable=SC2034
    DIE_CLEANUP=""
    remove_changed_file
fi

if [ "$RUN_ALL" -eq 1 ]; then
    SELECTED=""
    for SUITE_FILE in "$BASEDIR"/test/*.bats; do
        SUITE="${SUITE_FILE##*/}"
        select_suites "${SUITE%.bats}"
    done
fi

if [ -z "$SELECTED" ]; then
    info "No bats suite covers the changed paths; nothing to run"
    exit 0
fi

# Relative to the repo root, which the run starts from, so a repo path
# holding a space never reaches the unquoted list.
SUITE_FILES=""
for SUITE in $SELECTED; do
    # A name the map holds for a suite that has since been renamed or removed.
    [ -f "$BASEDIR/test/$SUITE.bats" ] || die "test/run-affected.sh maps a path to test/$SUITE.bats, which does not exist; update its map"
    SUITE_FILES="$SUITE_FILES test/$SUITE.bats"
done
# Sorted as whole file names, so the order matches a glob of test/*.bats and
# does not depend on the order the paths came in.
# shellcheck disable=SC2086 # SUITE_FILES is a list of plain names.
SUITE_FILES="$(printf '%s\n' $SUITE_FILES | sort)"

if [ "$LIST_ONLY" -eq 1 ]; then
    # shellcheck disable=SC2086 # SUITE_FILES is a list of plain names.
    printf '%s\n' $SUITE_FILES
    exit 0
fi

cd "$BASEDIR" || die "Failed to change to $BASEDIR"
# shellcheck disable=SC2086 # SUITE_FILES is a list of plain names.
exec bats $SUITE_FILES
