// OpenSSL's libcrypto for the passcode's scrypt. TDLib already links it: no new package.
#include <openssl/evp.h>
#include <openssl/crypto.h>
#include <openssl/rand.h>
#include <openssl/hmac.h>
