"""An application that uses the OpenSSL of its system, and then libpq."""

import ctypes
import hashlib
import ssl
import sys

library, connection = sys.argv[1:]
context = ssl.create_default_context()
digest = hashlib.sha256(b"before").hexdigest()

# Everything that libpq brings is visible to all other libraries.
libpq = ctypes.CDLL(library, mode=ctypes.RTLD_GLOBAL)
libpq.PQconnectdb.restype = ctypes.c_void_p
libpq.PQsslAttribute.restype = ctypes.c_char_p
libpq.PQerrorMessage.restype = ctypes.c_char_p
server = ctypes.c_void_p(libpq.PQconnectdb(connection.encode()))
if libpq.PQstatus(server) != 0:
    sys.exit(libpq.PQerrorMessage(server).decode())
assert libpq.PQsslAttribute(server, b"protocol") == b"TLSv1.3"

assert hashlib.sha256(b"before").hexdigest() == digest
assert ssl.create_default_context().cert_store_stats()
libpq.PQfinish(server)

with open("/proc/self/maps") as maps:
    loaded = {line.split("/")[-1].strip() for line in maps if "libcrypto" in line}
assert len(loaded) == 2, loaded
print("an application with", ssl.OPENSSL_VERSION, "can use libpq")
