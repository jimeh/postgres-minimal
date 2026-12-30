# Contents of the archives

All files are below the directory `postgresql/`.

| Path                  | Content                                                                                  |
| --------------------- | ---------------------------------------------------------------------------------------- |
| `bin/`                | `postgres`, `initdb`                                                                     |
|                       | For people and backups: `pg_ctl`, `psql`, `pg_dump`, `pg_dumpall`, `pg_restore`          |
|                       | For upgrades: `pg_upgrade`, `pg_controldata`, `pg_resetwal`, `vacuumdb`                  |
| `lib/`                | `libpq.so.5`, the modules of the server, the extensions                                  |
| `share/`              | Everything that PostgreSQL installs there: catalogs, time zones, text search, extensions |
| `COPYRIGHT`           | The PostgreSQL License                                                                   |
| `THIRD-PARTY-NOTICES` | Copyright notices of code from others inside PostgreSQL                                  |

Header files, static libraries, documentation, translations, and the other
client programs are not included.

## Extensions

`btree_gin`, `btree_gist`, `citext`, `hstore`, `intarray`, `ltree`,
`pg_stat_statements`, `pg_trgm`, `tablefunc`, and `unaccent`. PostgreSQL always
has `plpgsql`.

These are the data types, index types, and search functions that applications
use, and statistics about queries. [build/extensions](../build/extensions) is the
list. An extension can be added later, but removing one breaks the databases that
use it. `pgcrypto` needs OpenSSL, so it is not possible here. PostgreSQL has
`gen_random_uuid()` and `sha256()` without it. `fuzzystrmatch` has code with the
terms of Perl, a choice between the Artistic License and the GPL, so it is left
out too. `pg_trgm` also finds similar words.

## What is left out

The programs need only glibc, so PostgreSQL is built without everything that
needs another library.

| Left out                   | Effect                                                               |
| -------------------------- | -------------------------------------------------------------------- |
| OpenSSL                    | No encrypted connections. Use a local socket or a private network    |
| ICU                        | No ICU collations. The built-in `C.UTF-8` handles Unicode characters |
| lz4, zstd                  | Large values are compressed with PostgreSQL's own `pglz`             |
| zlib                       | `pg_dump` cannot compress. Pipe its output into another program      |
| readline                   | `psql` has no history and no line editing                            |
| LLVM                       | No JIT compilation of queries                                        |
| GSSAPI, LDAP, PAM, libcurl | No such logins                                                       |
| systemd, liburing, libnuma | No integration with these                                            |
| Perl, Python, Tcl, XML     | No such languages for functions, and no `xml` functions              |
| Translations               | All messages are in English                                          |

lz4 would be faster than `pglz`. But when a database has data that was compressed
with it, every later build must have it too. It can be added at any time, and
never be removed again.

## How it is built

- The source comes from postgresql.org and must have the checksum in
  [versions/](../versions).
- The build runs in a container of AlmaLinux 8 with GCC 14, without a network.
  AlmaLinux 8 has glibc 2.28, which decides the oldest system that works.
- The programs find `libpq` relative to their own path, so the directory can be
  anywhere. They do this with `DT_RPATH`, which wins over `LD_LIBRARY_PATH`, so
  they do not load the `libpq` of an application by accident.
- The programs are position independent, and use a stack protector, fortified
  functions, and read-only relocations.
- Two builds with the same builder image give the same bytes. The base image is
  pinned, but the compiler comes from the AlmaLinux repository when the image is
  built, so a later build can differ. The log of a build has the versions of the
  compiler and its tools.

PostgreSQL's own regression tests, and those of the extensions, run against every
archive. It is also used on Debian 10 and on a new Fedora, without a network and
with a read-only file system.

## Sizes

Measured with PostgreSQL 19.0 on x64:

| Part                                        | Compressed | Unpacked |
| ------------------------------------------- | ---------- | -------- |
| Whole archive                               | 7.4 MB     | 19.5 MB  |
| Programs other than `postgres` and `initdb` | 0.9 MB     | 2.1 MB   |
| Extensions                                  | 0.2 MB     | 0.8 MB   |

The programs could be in an archive of their own. That would save little, and an
upgrade needs some programs of the old version too.

## Licenses

PostgreSQL has the PostgreSQL License, which is similar to the MIT license. Some
files inside PostgreSQL have other terms. [build/notices](../build/notices) lists
them, and the build copies their notices from the source, so that they always
belong to the version. The licenses of Snowball and Unicode are not in the source
of PostgreSQL, so [build/licenses](../build/licenses) has them.

Two things are worth knowing:

- The parsers contain code that Bison generated. It has the GPL with an exception
  that allows any use in a program that is not itself a parser generator.
- The compiler adds small parts of its own runtime. They have the GPL with an
  exception that allows any use in compiled programs.
