# Bats Test Suite Instructions

> Load when: any work adds, changes or runs a bats suite under `test/`, or changes a file one covers and needs to know which suites to run.

[Back to Local Instructions Index](index.md)

## Running Only the Affected Suites

`test/run-affected.sh` runs only the bats files that cover the paths changed on the branch: the commits since the branch left `origin/main`, plus staged, unstaged and untracked files.

- `test/run-affected.sh` runs the selected suites.
- `test/run-affected.sh --list` prints the files it would run, one per line, and runs nothing.
- `test/run-affected.sh --base <ref>` compares with `<ref>` instead of `origin/main`.
- `test/run-affected.sh <path> ...` maps the given paths instead of asking git.

A documentation-only change (`ai/`, `.ai-instructions`, `CHANGELOG.md`, `CONTRIBUTING.md`, `COVERAGE.md`, `README.md`, `SECURITY.md`) runs nothing. A change to `lib/common`, `test/test_helper.bash` or `.github/workflows/test-shell-scripts.yml`, or to any path the map does not know, runs the full suite.

CI always runs the full suite (`bats --recursive test/`), so a gap in the map can only make a local run too narrow, never let a failure through. Run the full suite before handing off a change that touches shared code.

## Which Suites Cover Which Paths

| Changed path | Suites |
| --- | --- |
| `settings/scripts/db/` | `db`, `dev-scripts` |
| `settings/scripts/development/` | `development`, `dev-scripts` |
| `settings/scripts/general/` | `general`, `general-install-latest-dotnet`, `dotnet-environment`, `linux-dev-update`, `linux-dev-install`, `dev-scripts` |
| `settings/scripts/git/` | `git`, `dev-scripts` |
| `settings/scripts/linux/` | `linux`, `linux-dev-update`, `linux-dev-update-publish`, `linux-dev-install`, `units`, `install-steps`, `dev-scripts` |
| any other `settings/scripts/` path | `dev-scripts` |
| `settings/dotnet-env/`, `lib/dotnet-environment`, `install.d/dotnet-environment` | `dotnet-environment`, `general-install-latest-dotnet`, `dev-scripts`, `install`, `install-steps` |
| `settings/bash.bashrc.d/` | `shell-environment`, `units`, `test-helper` |
| `settings/shell-env/`, `settings/user-tmpfiles.d/` | `shell-environment` |
| any other `settings/` path | `install-steps` |
| `install.d/dev-scripts`, `install.d/git-environment` | `dev-scripts`, `install`, `install-steps` |
| `install.d/configure-pacman` | `pacman`, `install`, `install-steps` |
| `install.d/shell-environment` | `shell-environment`, `install`, `install-steps` |
| `install`, any other `install.d/` step | `install`, `install-steps` |
| `units/dev-update/` | `units`, `linux-dev-install`, `install-steps` |
| any other `units/` path | `units`, `install-steps` |
| `hooks/networkmanager/` | `network-manager-hooks`, `install-steps` |
| any other `hooks/` path | `install-steps` |
| `.github/actions/report-bats-results/` | `report-bats-results` |
| `test/linux_helper.bash` | the four `linux*` suites |
| `test/<suite>.bats` | that suite |
| `test/run-affected.sh` | `run-affected` |

The map lives in `map_path` in `test/run-affected.sh`. When a suite is added, renamed or split, update the map and this table in the same change: the script fails, naming the suite, when its map points at a bats file that does not exist, and `test/run-affected.bats` fails when a suite is not selected for a change to its own file. Nothing checks that a new suite is also selected for the files it tests, so add those paths to the map yourself; until then a change to them falls through to a narrower set, or to the full suite when the path is not mapped at all.

## Keeping Suites Fast

Each bats file must finish in under 60 seconds when run on its own with `bats --timing`, and the whole suite in under 3 minutes. Measure with `bats --timing --formatter tap test/<suite>.bats` before and after a change that adds slow tests.

- **Split a file before it passes 60 seconds.** Tests for one script that grow large go in their own file, named `<suite>-<part>.bats`, with shared helpers in a `<suite>_helper.bash` that each part loads: the `settings/scripts/linux/` tests are split across `linux.bats`, `linux-dev-update.bats`, `linux-dev-update-publish.bats` and `linux-dev-install.bats`, sharing `linux_helper.bash`; the `install-latest-dotnet` tests are in `general-install-latest-dotnet.bats`, apart from the rest of `general.bats`.
- **Never wait with a fixed sleep for another process.** Wait for the event itself. A test that holds a run lock passes a release pattern to `hold_lock_in_background` from `test/test_helper.bash`, together with `fake_failing_tools flock`, so the lock is released as soon as the code under test logs that it is waiting, rather than after a fixed number of seconds; the seconds given are only the most it is held for.
- **Stub slow external work** with the fakes in `test/test_helper.bash` (`fake_tools`, `fake_failing_tools`, `write_fake_script`, the fake `sudo`), and put any new shared fake there rather than in one suite.
- **Hoist expensive setup** that every test in a file shares and none changes into `setup_file`, rather than repeating it in `setup`.
- **Keep the helpers cheap.** `write_fake_script` and `ensure_fake_bin_dir` run many times per test, so they use shell builtins rather than starting a process per call.

A change made for speed keeps every existing assertion and test: moving tests between files must leave the total test count unchanged.
