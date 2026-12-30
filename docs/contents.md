# Contents of the archives

This page lists what an archive has, what it leaves out, and why. All files are
below the directory `postgresql/`:

| Path                  | Content                                                                                  |
| --------------------- | ---------------------------------------------------------------------------------------- |
| `bin/`                | The [programs](#programs)                                                                |
| `lib/`                | `libpq.so.5`, OpenSSL, the modules of the server, the extensions                         |
| `share/`              | Everything that PostgreSQL installs there: catalogs, time zones, text search, extensions |
| `COPYRIGHT`           | The PostgreSQL License                                                                   |
| `THIRD-PARTY-NOTICES` | The licenses of the libraries, and of code from others inside PostgreSQL                 |

## Programs

| Use                  | Programs                                                                                      |
| -------------------- | --------------------------------------------------------------------------------------------- |
| Server               | `postgres`, `initdb`, `pg_ctl`                                                                |
| Queries              | `psql`                                                                                        |
| Dumps                | `pg_dump`, `pg_dumpall`, `pg_restore`                                                         |
| Backups and replicas | `pg_basebackup`, `pg_receivewal`, `pg_combinebackup`, `pg_verifybackup`, `pg_rewind`          |
| Damaged data         | `pg_amcheck`, `pg_checksums`, `pg_waldump`                                                    |
| Upgrades             | `pg_upgrade`, and `pg_controldata`, `pg_resetwal`, and `vacuumdb`, which belong to an upgrade |

`pg_verifybackup` runs `pg_waldump` to check the WAL of a backup. `pg_amcheck` needs
the extension `amcheck` in each database that it checks, and creates it with the
option `--install-missing`.

The other programs of PostgreSQL are not included, such as `pgbench`, `ecpg`, and
`createdb`, which does the same as the SQL command. Header files, static libraries,
documentation, and translations are not included either.

## Extensions

The archives have the extensions and modules that come with PostgreSQL.
[build/extensions](../build/extensions) lists them, and PostgreSQL
[describes each one](https://www.postgresql.org/docs/current/contrib.html). The
list has the names of their directories in the source. One of them has several
extensions: `spi` has `autoinc`, `insert_username`, `moddatetime`, and `refint`.
`plpgsql` is always there.

Later releases can add an extension. They do not remove one, because that breaks
the databases that use it.

These are left out:

| Left out                                                | Reason                                                                                                                    |
| ------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| `fuzzystrmatch`                                         | It has code with the terms of Perl, a choice between the Artistic License and the GPL. `pg_trgm` also finds similar words |
| `uuid-ossp`                                             | It needs another library. `gen_random_uuid()` and `uuidv7()` are built in                                                 |
| `xml2`, `sepgsql`, and the ones for Perl and Python     | They need libraries or languages that are left out                                                                        |
| `intagg`                                                | It is obsolete. Its functions are built in                                                                                |
| `basic_archive`, `basebackup_to_shell`, `test_decoding` | They are examples for developers. `pgoutput`, the usual plugin for logical replication, is built in                       |

## Libraries

| Library | Use                                                                       |
| ------- | ------------------------------------------------------------------------- |
| OpenSSL | Encrypted connections of the server and of `libpq`, `pgcrypto`, `sslinfo` |
| lz4     | Large values, the WAL, dumps, and backups                                 |
| zstd    | The WAL, dumps, and backups                                               |
| zlib    | Dumps, backups, and `pgcrypto`                                            |

[build/libraries](../build/libraries) pins their versions.

PostgreSQL 19 compresses large values with lz4 by default when it has it. A
database with such values needs lz4 in every later build, so it is never removed.

lz4, zstd, and zlib are inside the programs that use them, and invisible for
extensions from elsewhere.

## OpenSSL

The archives have OpenSSL 3.5, a version with long support. **Its support ends on
8 April 2030**, and the archives have to move to a later one before that.

### Certificates of the system

`sslrootcert=system` works. OpenSSL looks at `/etc/pki/tls/cert.pem`,
`/etc/ssl/certs`, and `/etc/pki/tls/certs`, which covers Debian, Ubuntu, RHEL,
Fedora, SUSE, and Arch. Minimal containers often need the package
`ca-certificates`. If the certificates are in another place, set `SSL_CERT_FILE` or
`SSL_CERT_DIR`.

### Configuration

OpenSSL reads `/etc/postgres-minimal/openssl.cnf` if it exists, or the file in the
variable `OPENSSL_CONF`. It does not use the `openssl.cnf` of the system, which can
be for another version.

### Old ciphers

Blowfish, CAST5, and DES are off in the functions of `pgcrypto` for encryption, as
usual with OpenSSL 3. Password hashes with `crypt()` do not need them.

To read old data, start the server with `OPENSSL_CONF` set to a file with this
content:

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

### Next to another OpenSSL

An application can load `libpq.so.5` and use another OpenSSL at the same time. The
same is true for an extension from elsewhere in the server. The archives have two
copies of OpenSSL for this:

- **`libpq.so.5` has one inside**, which is invisible for the application. A
  shared library is not enough, because the functions of an OpenSSL that is a part
  of the application, as in Node.js, win over those of a library.
- **The server, its extensions, and the programs** use the libraries in `lib/`.
  They are called `libcrypto-postgres-minimal.so.3` and
  `libssl-postgres-minimal.so.3`, and their functions have a version of their own,
  so they do not mix with others.

This has two effects on applications that load `libpq`:

- They must not pass the results of `PQgetssl` and `PQsslStruct` to their own
  OpenSSL. `PQsslAttribute` gives the details of a connection instead.
- `libpq.so.5` stays in memory after `dlclose`, like OpenSSL itself, because
  OpenSSL cleans up when the process ends.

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

- **Sources** come from postgresql.org and from the releases of the libraries on
  GitHub. They must have the checksums in [versions/](../versions) and
  [build/libraries](../build/libraries).
- **The build** runs in a container of AlmaLinux 8 with GCC 14, without a network.
  AlmaLinux 8 has glibc 2.28, which decides the oldest system that works.
- **The directory can be anywhere**, because the programs find `libpq` and OpenSSL
  relative to their own path. They do this with `DT_RPATH`, which wins over
  `LD_LIBRARY_PATH`, so they do not load the `libpq` of an application by accident.
- **The programs are hardened.** They are position independent, and use a stack
  protector, fortified functions, and read-only relocations.
- **Repeated builds** with the same builder image give the same bytes. The base
  image is pinned, but the compiler comes from the AlmaLinux repository when the
  image is built, so a later build can differ. The log of a build has the versions
  of the compiler and its tools.

## How it is tested

Every archive must pass these tests on its own architecture:

- PostgreSQL's regression tests, and the regression and isolation tests of the
  extensions. The TAP tests of PostgreSQL do not run, because they need Perl modules
  and programs that the archives do not have.
- Use on Debian 10, AlmaLinux 8, and a recent Fedora, without a network and with a
  read-only file system. This covers every compression, dumps, backups, a replica
  that takes over, an upgrade with `pg_upgrade`, TLS with certificates, and an
  application that has functions with the names of OpenSSL.

## Sizes

Measured with PostgreSQL 19.0 on x64:

| Part                                        | Compressed | Unpacked |
| ------------------------------------------- | ---------- | -------- |
| Whole archive                               | 16.1 MB    | 42.2 MB  |
| OpenSSL, both copies                        | 4.6 MB     | 12.8 MB  |
| Programs other than `postgres` and `initdb` | 4.2 MB     | 9.6 MB   |
| Extensions                                  | 0.7 MB     | 2.4 MB   |

The programs could be in an archive of their own, but a server needs some of them
for an upgrade.

## Licenses

| Part       | License                                                 |
| ---------- | ------------------------------------------------------- |
| PostgreSQL | PostgreSQL License, which is similar to the MIT license |
| OpenSSL    | Apache License 2.0                                      |
| lz4        | BSD 2-Clause License                                    |
| zstd       | BSD 3-Clause License                                    |
| zlib       | zlib License                                            |

zstd offers a choice between the BSD license and the GPL, and it is used here under
the BSD license.

Some files inside PostgreSQL have other terms. [build/notices](../build/notices)
lists them. The build copies their notices, and the licenses of the libraries,
from the sources, so that they always belong to the version. The licenses of
Snowball and Unicode are not in the source of PostgreSQL, so
[build/licenses](../build/licenses) has them.

Two parts have the GPL with an exception:

- The parsers contain code that Bison generated. The exception allows any use in a
  program that is not itself a parser generator.
- The compiler adds small parts of its own runtime. The exception allows any use in
  compiled programs.
