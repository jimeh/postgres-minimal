# Contents of the archives

All files are below the directory `postgresql/`.

| Path                  | Content                                                                                  |
| --------------------- | ---------------------------------------------------------------------------------------- |
| `bin/`                | `postgres`, `initdb`                                                                     |
|                       | For people and backups: `pg_ctl`, `psql`, `pg_dump`, `pg_dumpall`, `pg_restore`          |
|                       | For upgrades: `pg_upgrade`, `pg_controldata`, `pg_resetwal`, `vacuumdb`                  |
| `lib/`                | `libpq.so.5`, OpenSSL, the modules of the server, the extensions                         |
| `share/`              | Everything that PostgreSQL installs there: catalogs, time zones, text search, extensions |
| `COPYRIGHT`           | The PostgreSQL License                                                                   |
| `THIRD-PARTY-NOTICES` | The licenses of the libraries, and of code from others inside PostgreSQL                 |

Header files, static libraries, documentation, translations, and the other
client programs are not included.

## Extensions

The archives have the extensions and modules that come with PostgreSQL. The list
is in [build/extensions](../build/extensions), and PostgreSQL
[describes each one](https://www.postgresql.org/docs/current/contrib.html). They
have the names of their directories in the source: `spi` has `autoinc`,
`insert_username`, `moddatetime`, and `refint`. `plpgsql` is always there.

An extension can be added later, but removing one breaks the databases that use
it. These are left out:

| Left out                                                | Reason                                                                                                                    |
| ------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| `fuzzystrmatch`                                         | It has code with the terms of Perl, a choice between the Artistic License and the GPL. `pg_trgm` also finds similar words |
| `uuid-ossp`                                             | It needs another library. `gen_random_uuid()` and `uuidv7()` are built in                                                 |
| `xml2`, `sepgsql`, and the ones for Perl and Python     | They need libraries or languages that are left out                                                                        |
| `intagg`                                                | It is obsolete. Its functions are built in                                                                                |
| `basic_archive`, `basebackup_to_shell`, `test_decoding` | They are examples for developers. `pgoutput`, the usual plugin for logical replication, is built in                       |

## Libraries

[build/libraries](../build/libraries) pins their versions.

| Library | Use                                                                       |
| ------- | ------------------------------------------------------------------------- |
| OpenSSL | Encrypted connections of the server and of `libpq`, `pgcrypto`, `sslinfo` |
| lz4     | Large values, the WAL, and dumps                                          |
| zstd    | The WAL and dumps                                                         |
| zlib    | Dumps, and `pgcrypto`                                                     |

PostgreSQL 19 compresses large values with lz4 by default when it has it. A
database with such values needs lz4 in every later build, so it is never removed.

### OpenSSL

The archives have OpenSSL 3.5, a version with long support. **Its support ends on
8 April 2030**, and the archives have to move to a later one before that.

- **Two copies.** `libpq.so.5` has one inside, which is invisible for the
  application that loads it. So the application can use another OpenSSL at the same
  time, also if that one is a part of its program, as in Node.js. An application
  must not pass the results of `PQgetssl` and `PQsslStruct` to its own OpenSSL.
  `PQsslAttribute` gives the details of a connection instead.
- **Its own names.** The server, its extensions, and the programs use the
  libraries in `lib/`. They are called `libcrypto-postgres-minimal.so.3` and
  `libssl-postgres-minimal.so.3`, and their functions have a version of their own.
  So an extension from elsewhere can bring another OpenSSL.
- **It stays loaded.** OpenSSL cleans up when the process ends. So `libpq.so.5`
  stays in the memory of an application after `dlclose`, like OpenSSL itself.
- **Certificates of the system.** `sslrootcert=system` works. OpenSSL looks at
  `/etc/pki/tls/cert.pem`, `/etc/ssl/certs`, and `/etc/pki/tls/certs`, which
  covers Debian, Ubuntu, RHEL, Fedora, SUSE, and Arch. Minimal containers often
  need the package `ca-certificates`. For another place, set `SSL_CERT_FILE` or
  `SSL_CERT_DIR`.
- **Configuration.** The `openssl.cnf` of the system is not used, because it can
  be for another version. OpenSSL reads `/etc/postgres-minimal/openssl.cnf` if it
  exists, or the file in the variable `OPENSSL_CONF`.
- **Old ciphers.** As usual with OpenSSL 3, Blowfish, CAST5, and DES are off in
  the functions of `pgcrypto` for encryption. Password hashes with
  `crypt()` do not need them. To read old data, start the server with
  `OPENSSL_CONF` set to a file with this content:

  ```ini
  openssl_conf = openssl_init

  [openssl_init]
  providers = providers

  [providers]
  default = enabled
  legacy = enabled

  [enabled]
  activate = 1
  ```

## What is left out

| Left out                   | Effect                                                               |
| -------------------------- | -------------------------------------------------------------------- |
| ICU                        | No ICU collations. The built-in `C.UTF-8` handles Unicode characters |
| readline                   | `psql` has no history and no line editing                            |
| LLVM                       | No JIT compilation of queries                                        |
| GSSAPI, LDAP, PAM, libcurl | No such logins                                                       |
| systemd, liburing, libnuma | No integration with these                                            |
| Perl, Python, Tcl, XML     | No such languages for functions, and no `xml` functions              |
| Translations               | All messages are in English                                          |

## How it is built

- The sources come from postgresql.org and from the releases of the libraries on
  GitHub. They must have the checksums in [versions/](../versions) and
  [build/libraries](../build/libraries).
- The build runs in a container of AlmaLinux 8 with GCC 14, without a network.
  AlmaLinux 8 has glibc 2.28, which decides the oldest system that works.
- The programs find `libpq` and OpenSSL relative to their own path, so the
  directory can be anywhere. They do this with `DT_RPATH`, which wins over
  `LD_LIBRARY_PATH`, so they do not load the `libpq` of an application by accident.
- lz4, zstd, and zlib are inside the programs that use them, and invisible for
  other extensions.
- The programs are position independent, and use a stack protector, fortified
  functions, and read-only relocations.
- Two builds with the same builder image give the same bytes. The base image is
  pinned, but the compiler comes from the AlmaLinux repository when the image is
  built, so a later build can differ. The log of a build has the versions of the
  compiler and its tools.

PostgreSQL's own regression tests, and the regression and isolation tests of the
extensions, run against every archive. The TAP tests of PostgreSQL do not run,
because they need Perl modules and programs that the archives do not have. Every
archive is also used on Debian 10, AlmaLinux 8, and a new Fedora, without a
network and with a read-only file system. That covers every compression, TLS with
certificates, and an application that has functions with the names of OpenSSL.

## Sizes

Measured with PostgreSQL 19.0 on x64:

| Part                                        | Compressed | Unpacked |
| ------------------------------------------- | ---------- | -------- |
| Whole archive                               | 14.0 MB    | 37.4 MB  |
| OpenSSL, both copies                        | 4.6 MB     | 12.8 MB  |
| Programs other than `postgres` and `initdb` | 2.1 MB     | 4.8 MB   |
| Extensions                                  | 0.7 MB     | 2.4 MB   |

The programs could be in an archive of their own. That would save about 2 MB, and
an upgrade needs some programs of the old version too.

## Licenses

PostgreSQL has the PostgreSQL License, which is similar to the MIT license. Some
files inside PostgreSQL have other terms. [build/notices](../build/notices) lists
them, and the build copies their notices from the source, so that they always
belong to the version. The licenses of Snowball and Unicode are not in the source
of PostgreSQL, so [build/licenses](../build/licenses) has them.

zlib, lz4, zstd, and OpenSSL have the zlib License, the BSD 2-Clause License, the
BSD 3-Clause License, and the Apache License 2.0. zstd offers a choice between
the BSD license and the GPL, and it is used here under the BSD license. The build
copies these licenses from the sources too.

Two things are worth knowing:

- The parsers contain code that Bison generated. It has the GPL with an exception
  that allows any use in a program that is not itself a parser generator.
- The compiler adds small parts of its own runtime. They have the GPL with an
  exception that allows any use in compiled programs.
