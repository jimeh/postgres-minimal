# Guide for agents

This repository builds, tests, and releases small PostgreSQL servers. The
[README](README.md) explains it to users.

| Path                     | Content                                                                                      |
| ------------------------ | -------------------------------------------------------------------------------------------- |
| `versions/<major>.env`   | The pinned PostgreSQL versions. No other file has one                                        |
| `build/`                 | What goes into an archive, with the pinned libraries. `build/linux` has all that needs Linux |
| `scripts/`               | Scripts of CI and releases, with tests in `*_test.sh`                                        |
| `cmd/update-postgresql/` | The daily update                                                                             |
| `docs/`                  | [Contents](docs/contents.md), [releases](docs/releasing.md), [updates](docs/updates.md)      |

## Tasks

- `mise run setup` installs the tools, and a Git hook that runs the linters and
  format checks before every commit.
- `mise run check` runs all linters, format checks, and tests of the scripts and
  the Go code. Run it before you finish.
- `scripts/check-versions.sh origin/main` compares `versions/` and
  `build/libraries` with `main`, as CI does. `mise run check` only checks their
  format, so run this too after you change them. Run `git fetch` before it.
- `mise run format` formats all files.
- `mise run build` and `mise run test` make and test an archive in Docker. Run
  them after a change in `build/`. They take some minutes, and `BUILD_JOBS`
  limits the processors.
- `mise tasks` lists the others.

## Rules

- Sign all commits. GitHub does not merge a pull request with unsigned ones.
- The title of a pull request becomes the commit message on `main` and a line in the
  release notes. Begin it with a type, such as `fix:` or `docs:`.
- Merging a change of `VERSION` or `BUILD` publishes an immutable release.
- The build jobs in CI do not install Mise. Scripts that they run need only
  Docker, Bash, curl, jq, gh, and coreutils.
- Pull requests from forks run CI. Never use `pull_request_target`, and never put
  an untrusted value into a script with `${{ }}`.
- A change of `build/libraries` needs a new release of every major version: a higher
  `BUILD`, or a higher `VERSION` with `BUILD=1`.
- The update command uses only the standard library.
- Removing an extension, a program, or a feature of the build breaks databases or
  applications that use it.
- Write simple English with complete sentences. Update the document that
  describes a behavior together with the behavior.
