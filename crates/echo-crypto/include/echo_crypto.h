#ifndef ECHO_CRYPTO_H
#define ECHO_CRYPTO_H

#ifdef __cplusplus
extern "C" {
#endif

// Calls into echo-crypto with a JSON request, returns a malloc'd JSON reply.
// Free the reply with echo_crypto_free.
char *echo_crypto_call(const char *input);
void echo_crypto_free(char *ptr);

#ifdef __cplusplus
}
#endif

#endif
