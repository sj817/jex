// Thin ABI-safe C shim over Mbed-TLS 3.6.3 for Jex (RSA + TLS Server + ALPN Client).
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "mbedtls/asn1.h"
#include "mbedtls/cipher.h"
#include "mbedtls/ctr_drbg.h"
#include "mbedtls/entropy.h"
#include "mbedtls/md.h"
#include "mbedtls/oid.h"
#include "mbedtls/pem.h"
#include "mbedtls/pk.h"
#include "mbedtls/pkcs5.h"
#include "mbedtls/platform_util.h"
#include "mbedtls/rsa.h"
#include "mbedtls/ssl.h"
#include "mbedtls/x509_crt.h"
#include "psa/crypto.h"

#ifdef _WIN32
#include <windows.h>
static CRITICAL_SECTION g_rng_lock;
static INIT_ONCE g_rng_once = INIT_ONCE_STATIC_INIT;
static BOOL CALLBACK jex_init_lock_cb(PINIT_ONCE o, PVOID p, PVOID *c) {
  (void)o;
  (void)p;
  (void)c;
  InitializeCriticalSection(&g_rng_lock);
  return TRUE;
}

static void jex_lock(void) {
  InitOnceExecuteOnce(&g_rng_once, jex_init_lock_cb, NULL, NULL);
  EnterCriticalSection(&g_rng_lock);
}

static void jex_unlock(void) { LeaveCriticalSection(&g_rng_lock); }
#else
#include <pthread.h>
static pthread_mutex_t g_rng_lock = PTHREAD_MUTEX_INITIALIZER;
static void jex_lock(void) { pthread_mutex_lock(&g_rng_lock); }
static void jex_unlock(void) { pthread_mutex_unlock(&g_rng_lock); }
#endif

static int g_rng_ready = 0;
static mbedtls_entropy_context g_entropy;
static mbedtls_ctr_drbg_context g_ctr_drbg;

static int jex_ensure_rng(void) {
  jex_lock();
  if (!g_rng_ready) {
    psa_crypto_init();
    mbedtls_entropy_init(&g_entropy);
    mbedtls_ctr_drbg_init(&g_ctr_drbg);
    const char *pers = "jex-mbedtls";
    if (mbedtls_ctr_drbg_seed(&g_ctr_drbg, mbedtls_entropy_func, &g_entropy,
                              (const unsigned char *)pers, strlen(pers)) != 0) {
      jex_unlock();
      return -1;
    }
    g_rng_ready = 1;
  }
  jex_unlock();
  return 0;
}

static int jex_rng_cb(void *ctx, unsigned char *buf, size_t len) {
  (void)ctx;
  if (jex_ensure_rng() != 0) return -1;
  jex_lock();
  int rc = mbedtls_ctr_drbg_random(&g_ctr_drbg, buf, len);
  jex_unlock();
  return rc;
}

void jex_mb_free(void *p) { free(p); }

#include "c-shim-mbedtls-rsa.h"
#include "c-shim-mbedtls-rsa-ops.h"
#include "c-shim-mbedtls-tls.h"
#include "c-shim-mbedtls-p12.h"
