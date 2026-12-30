// An application that has functions with the names of OpenSSL, as Node.js does,
// and that loads libpq only for a while. test-use.sh runs it.

#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// -rdynamic exports these, so they win over the functions of shared libraries.
#define NEVER_CALLED(name)                                      \
  void name(void);                                              \
  void name(void) {                                             \
    fputs("libpq called " #name " of the application\n", stderr); \
    abort();                                                    \
  }
NEVER_CALLED(CRYPTO_malloc)
NEVER_CALLED(ERR_clear_error)
NEVER_CALLED(EVP_DigestInit_ex)
NEVER_CALLED(EVP_MD_CTX_new)
NEVER_CALLED(OPENSSL_init_crypto)
NEVER_CALLED(OPENSSL_init_ssl)
NEVER_CALLED(RAND_bytes)
NEVER_CALLED(SSL_CTX_new)
NEVER_CALLED(SSL_CTX_set_default_verify_paths)
NEVER_CALLED(SSL_connect)
NEVER_CALLED(SSL_new)
NEVER_CALLED(TLS_method)

static void *find(void *libpq, const char *name) {
  void *function = dlsym(libpq, name);
  if (function == NULL) {
    fprintf(stderr, "%s\n", dlerror());
    exit(1);
  }
  return function;
}

int main(int argc, char **argv) {
  if (argc != 3) {
    fprintf(stderr, "usage: %s LIBPQ CONNECTION\n", argv[0]);
    return 2;
  }
  void *libpq = dlopen(argv[1], RTLD_NOW | RTLD_GLOBAL);
  if (libpq == NULL) {
    fprintf(stderr, "%s\n", dlerror());
    return 1;
  }
  void *(*connect)(const char *) = find(libpq, "PQconnectdb");
  int (*status)(void *) = find(libpq, "PQstatus");
  const char *(*attribute)(void *, const char *) = find(libpq, "PQsslAttribute");
  const char *(*error)(void *) = find(libpq, "PQerrorMessage");
  void (*finish)(void *) = find(libpq, "PQfinish");

  void *server = connect(argv[2]);
  if (status(server) != 0) {
    fprintf(stderr, "no connection: %s\n", error(server));
    return 1;
  }
  const char *protocol = attribute(server, "protocol");
  if (protocol == NULL || strcmp(protocol, "TLSv1.3") != 0) {
    fputs("the connection does not use TLS 1.3\n", stderr);
    return 1;
  }
  finish(server);

  // OpenSSL cleans up when threads and the process end.
  dlclose(libpq);
  if (dlopen(argv[1], RTLD_NOW | RTLD_NOLOAD) == NULL) {
    fputs("libpq does not stay loaded\n", stderr);
    return 1;
  }
  puts("an application with functions of the same names can use libpq");
  return 0;
}
