<div align="center">

# postgres-minimal

**Small, self-contained PostgreSQL servers for Linux and macOS.**

[![GitHub Release](https://img.shields.io/github/v/release/jimeh/postgres-minimal?logo=github&label=Release)](https://github.com/jimeh/postgres-minimal/releases/latest)
[![PostgreSQL 19](https://img.shields.io/badge/PostgreSQL-19-4169e1?logo=postgresql&logoColor=white)](#supported-versions)
[![GitHub Issues](https://img.shields.io/github/issues/jimeh/postgres-minimal?logo=github&label=Issues)](https://github.com/jimeh/postgres-minimal/issues)
[![GitHub Pull Requests](https://img.shields.io/github/issues-pr/jimeh/postgres-minimal?logo=github&label=PRs)](https://github.com/jimeh/postgres-minimal/pulls)
[![License](https://img.shields.io/github/license/jimeh/postgres-minimal?label=License)](https://github.com/jimeh/postgres-minimal/blob/main/LICENSE)

</div>

postgres-minimal compiles PostgreSQL from the official source, and publishes it
as one archive for each system and architecture. It runs from any directory:

```console
$ tar -xzf postgresql-19.0-2-linux-x64.tar.gz
$ postgresql/bin/postgres --version
postgres (PostgreSQL) 19.0
```

There is nothing to install, and it needs no root. It is for applications that
bring their own database server, and for tests. To try it,
[download an archive](#download) and [start a server](#start-a-server).

## What is inside

- The server, `initdb`, and all files that they need.
- `psql`, `pg_ctl`, and the tools for dumps, backups, replicas, and upgrades.
- The extensions that come with PostgreSQL, such as `pg_trgm`, `pgcrypto`,
  `postgres_fdw`, and `pg_stat_statements`.
- TLS with OpenSSL, and compression with lz4, zstd, and zlib.

An archive has 14 to 16 MB and unpacks to about 40 MB. It has all libraries that it
needs, except those of the system. ICU, JIT compilation, and languages such as
Python are left out. [Contents of the archives](docs/contents.md) has the full
list and the reasons.

## Requirements

- **Linux** on x64 or arm64 with glibc 2.28 or newer, such as Debian 10, Ubuntu
  20.04, RHEL 8, or any later version. Alpine and other systems with musl do not
  work.
- **macOS** 11 or newer, on Apple silicon (arm64) or Intel (x64). Every archive is
  tested on macOS 15 and on the newest macOS for its architecture. macOS 11 to 14
  should work, but they are untested.

## Supported versions

| PostgreSQL | Archives                                                               |
| ---------- | ---------------------------------------------------------------------- |
| 19         | `postgresql-19.<minor>-<build>-<linux or macos>-<x64 or arm64>.tar.gz` |

A release has one PostgreSQL version and one build of it: `19.0-1` is the first
build of PostgreSQL 19.0. New minor versions usually follow some days after
PostgreSQL publishes them. A fix in one of the libraries gives a new build, such as
`19.0-2`.

## Download

Choose a version from the
[releases](https://github.com/jimeh/postgres-minimal/releases). For another system
or architecture, replace `linux-x64`:

```bash
release=19.0-2
archive="postgresql-$release-linux-x64.tar.gz"
url="https://github.com/jimeh/postgres-minimal/releases/download/$release"
curl --fail --location --remote-name-all "$url/$archive" "$url/SHA256SUMS"
sha256sum --check --ignore-missing SHA256SUMS
```

On macOS, the last command is `shasum -a 256 --check --ignore-missing SHA256SUMS`.

`SHA256SUMS` finds a broken download. To prove that this repository published the
file, and that its release workflow built it, use the
[GitHub CLI](https://cli.github.com):

```bash
gh release verify-asset "$release" "$archive" --repo jimeh/postgres-minimal
gh attestation verify "$archive" --repo jimeh/postgres-minimal \
  --signer-workflow jimeh/postgres-minimal/.github/workflows/release-version.yml
```

Then unpack it. All files are in the directory `postgresql`:

```bash
tar -xzf "$archive"
```

The programs for macOS are signed and notarized by Apple. After a download with a
browser, macOS asks Apple about a program when it starts for the first time, and
that needs the internet. [Signatures](docs/contents.md#signatures-on-macos) has the
details.

## Start a server

PostgreSQL refuses to run as root, so use an ordinary user. This server only
listens on a socket in its data directory, and only accepts the user who started
it:

```bash
postgresql/bin/initdb --pgdata data --auth-local peer --auth-host reject \
  --encoding UTF8 --locale C \
  --locale-provider builtin --builtin-locale C.UTF-8
postgresql/bin/postgres -D data -c listen_addresses= \
  -c unix_socket_directories="$PWD/data"
```

Connect to it from another terminal, in the same directory:

```bash
postgresql/bin/psql --host "$PWD/data" postgres
```

The built-in locale `C.UTF-8` gives the same results on every system. Locales of
the operating system also work, but their sort order can change with an update of
the system, and that breaks indexes.

## Update a server

- **A new minor version or build** uses the same data directory. Stop the server,
  replace the `postgresql` directory, and start the server again.
- **A new major version** needs
  [`pg_upgrade`](https://www.postgresql.org/docs/current/pgupgrade.html), with the
  programs of both versions.

## Build it yourself

The archive is for the architecture of the machine. For Linux, this needs Docker,
Bash, and curl:

```bash
build/linux/build.sh 19
build/linux/test.sh 19
```

For macOS, it needs Xcode or its command line tools, and nothing else:

```bash
build/macos/build.sh 19
build/macos/test.sh 19
```

The result is in `dist/`. `BUILD_JOBS=2` limits the build to two processors.

To work on this repository, install [Mise](https://mise.jdx.dev). `mise run setup`
installs the other tools, and `mise run check` runs all checks before a pull
request.

## Documents

- [Contents of the archives](docs/contents.md): programs, extensions, libraries,
  and what is left out.
- [Releases](docs/releasing.md): version numbers, and how to publish.
- [Updates](docs/updates.md): how new versions of PostgreSQL, the libraries, and the
  tools get here.

## License

The scripts in this repository have the [MIT license](LICENSE). The archives
contain PostgreSQL, which has the
[PostgreSQL License](https://www.postgresql.org/about/licence/). It is in the
file `COPYRIGHT` of each archive. `THIRD-PARTY-NOTICES` has the licenses of
OpenSSL, lz4, zstd, and zlib, and the terms of code from others inside PostgreSQL.

This is not a project of the PostgreSQL Global Development Group.
