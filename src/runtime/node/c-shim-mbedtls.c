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
  (void)o; (void)p; (void)c;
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

static mbedtls_md_type_t map_md(int md_id) {
  switch (md_id) {
    case 1: return MBEDTLS_MD_SHA1;
    case 2: return MBEDTLS_MD_SHA256;
    case 3: return MBEDTLS_MD_SHA384;
    case 4: return MBEDTLS_MD_SHA512;
    case 5: return MBEDTLS_MD_SHA224;
    default: return MBEDTLS_MD_NONE;
  }
}

static int write_asn1_len(uint8_t *dst, size_t len) {
  if (len < 128) {
    dst[0] = (uint8_t)len;
    return 1;
  }
  if (len < 256) {
    dst[0] = 0x81;
    dst[1] = (uint8_t)len;
    return 2;
  }
  dst[0] = 0x82;
  dst[1] = (uint8_t)((len >> 8) & 0xff);
  dst[2] = (uint8_t)(len & 0xff);
  return 3;
}

// Wrap RSA PKCS#1 private key DER in PKCS#8 PrivateKeyInfo DER.
static int wrap_rsa_pkcs8(const uint8_t *pkcs1, size_t pkcs1_len,
                          uint8_t **out, size_t *out_len) {
  static const uint8_t alg_id[] = {
      0x02, 0x01, 0x00,
      0x30, 0x0d,
      0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01,
      0x05, 0x00};
  uint8_t oct_hdr[4], seq_hdr[4];
  oct_hdr[0] = 0x04;
  int oct_hl = 1 + write_asn1_len(oct_hdr + 1, pkcs1_len);
  size_t inner_len = sizeof(alg_id) + (size_t)oct_hl + pkcs1_len;
  seq_hdr[0] = 0x30;
  int seq_hl = 1 + write_asn1_len(seq_hdr + 1, inner_len);
  size_t total = (size_t)seq_hl + inner_len;
  uint8_t *buf = (uint8_t *)malloc(total);
  if (!buf) return -1;
  size_t off = 0;
  memcpy(buf + off, seq_hdr, (size_t)seq_hl); off += (size_t)seq_hl;
  memcpy(buf + off, alg_id, sizeof(alg_id)); off += sizeof(alg_id);
  memcpy(buf + off, oct_hdr, (size_t)oct_hl); off += (size_t)oct_hl;
  memcpy(buf + off, pkcs1, pkcs1_len);
  *out = buf;
  *out_len = total;
  return 0;
}

static int encode_pem(const char *header, const char *footer,
                      const uint8_t *der, size_t der_len,
                      uint8_t **out, size_t *out_len) {
  size_t cap = der_len * 2 + strlen(header) + strlen(footer) + 128;
  uint8_t *buf = (uint8_t *)malloc(cap);
  if (!buf) return -1;
  size_t olen = 0;
  int rc = mbedtls_pem_write_buffer(header, footer, der, der_len, buf, cap, &olen);
  if (rc != 0) {
    free(buf);
    return rc;
  }
  if (olen > 0 && buf[olen - 1] == '\0') olen--;
  *out = buf;
  *out_len = olen;
  return 0;
}

static int export_pk_der(mbedtls_pk_context *pk, int is_priv, int is_pkcs1,
                         uint8_t **out, size_t *out_len) {
  uint8_t tmp[16384];
  int n;
  if (is_priv) {
    n = mbedtls_pk_write_key_der(pk, tmp, sizeof(tmp));
    if (n < 0) return n;
    const uint8_t *raw = tmp + sizeof(tmp) - (size_t)n;
    if (is_pkcs1) {
      uint8_t *dup = (uint8_t *)malloc((size_t)n);
      if (!dup) return -1;
      memcpy(dup, raw, (size_t)n);
      *out = dup;
      *out_len = (size_t)n;
      return 0;
    }
    return wrap_rsa_pkcs8(raw, (size_t)n, out, out_len);
  }
  if (is_pkcs1) {
    unsigned char *p = tmp + sizeof(tmp);
    n = mbedtls_pk_write_pubkey(&p, tmp, pk);
    if (n < 0) return n;
    uint8_t *dup = (uint8_t *)malloc((size_t)n);
    if (!dup) return -1;
    memcpy(dup, p, (size_t)n);
    *out = dup;
    *out_len = (size_t)n;
    return 0;
  }
  n = mbedtls_pk_write_pubkey_der(pk, tmp, sizeof(tmp));
  if (n < 0) return n;
  uint8_t *dup = (uint8_t *)malloc((size_t)n);
  if (!dup) return -1;
  memcpy(dup, tmp + sizeof(tmp) - (size_t)n, (size_t)n);
  *out = dup;
  *out_len = (size_t)n;
  return 0;
}

static uint64_t rsa_get_exponent(const mbedtls_rsa_context *rsa) {
  mbedtls_mpi E;
  mbedtls_mpi_init(&E);
  uint64_t val = 65537;
  if (mbedtls_rsa_export(rsa, NULL, NULL, NULL, NULL, &E) == 0) {
    uint8_t be[8] = {0};
    size_t sz = mbedtls_mpi_size(&E);
    if (sz <= 8 && mbedtls_mpi_write_binary(&E, be + (8 - sz), sz) == 0) {
      val = 0;
      for (int i = 0; i < 8; i++) val = (val << 8) | be[i];
    }
  }
  mbedtls_mpi_free(&E);
  return val;
}

int jex_rsa_keygen(int bits, int exponent,
                   uint8_t **pkcs8_out, size_t *pkcs8_len,
                   uint8_t **spki_out, size_t *spki_len) {
  if (jex_ensure_rng() != 0) return -1;
  mbedtls_pk_context pk;
  mbedtls_pk_init(&pk);
  int rc = mbedtls_pk_setup(&pk, mbedtls_pk_info_from_type(MBEDTLS_PK_RSA));
  if (rc == 0) {
    rc = mbedtls_rsa_gen_key(mbedtls_pk_rsa(pk), jex_rng_cb, NULL,
                             (unsigned int)bits, exponent);
  }
  if (rc == 0) rc = export_pk_der(&pk, 1, 0, pkcs8_out, pkcs8_len);
  if (rc == 0) {
    rc = export_pk_der(&pk, 0, 0, spki_out, spki_len);
    if (rc != 0) { free(*pkcs8_out); *pkcs8_out = NULL; }
  }
  mbedtls_pk_free(&pk);
  return rc;
}

int jex_rsa_parse_pub(const uint8_t *in, size_t in_len, int is_pem,
                      uint8_t **spki_out, size_t *spki_len,
                      int *bits_out, uint64_t *exp_out) {
  mbedtls_pk_context pk;
  mbedtls_pk_init(&pk);
  uint8_t *buf = (uint8_t *)malloc(in_len + 1);
  if (!buf) { mbedtls_pk_free(&pk); return -1; }
  memcpy(buf, in, in_len);
  buf[in_len] = '\0';
  size_t parse_len = is_pem ? in_len + 1 : in_len;
  int rc = mbedtls_pk_parse_public_key(&pk, buf, parse_len);
  if (rc != 0) {
    mbedtls_x509_crt crt;
    mbedtls_x509_crt_init(&crt);
    if (mbedtls_x509_crt_parse(&crt, buf, parse_len) == 0 &&
        mbedtls_pk_get_type(&crt.pk) == MBEDTLS_PK_RSA) {
      rc = export_pk_der(&crt.pk, 0, 0, spki_out, spki_len);
      if (rc == 0) {
        *bits_out = (int)mbedtls_pk_get_bitlen(&crt.pk);
        *exp_out = rsa_get_exponent(mbedtls_pk_rsa(crt.pk));
      }
      mbedtls_x509_crt_free(&crt);
      free(buf);
      mbedtls_pk_free(&pk);
      return rc;
    }
    mbedtls_x509_crt_free(&crt);
  }
  free(buf);
  if (rc == 0 && mbedtls_pk_get_type(&pk) != MBEDTLS_PK_RSA) rc = -2;
  if (rc == 0) rc = export_pk_der(&pk, 0, 0, spki_out, spki_len);
  if (rc == 0) {
    *bits_out = (int)mbedtls_pk_get_bitlen(&pk);
    *exp_out = rsa_get_exponent(mbedtls_pk_rsa(pk));
  }
  mbedtls_pk_free(&pk);
  return rc;
}

int jex_rsa_parse_priv(const uint8_t *in, size_t in_len, int is_pem,
                       uint8_t **pkcs8_out, size_t *pkcs8_len,
                       uint8_t **spki_out, size_t *spki_len,
                       int *bits_out, uint64_t *exp_out) {
  if (jex_ensure_rng() != 0) return -1;
  mbedtls_pk_context pk;
  mbedtls_pk_init(&pk);
  uint8_t *buf = (uint8_t *)malloc(in_len + 1);
  if (!buf) { mbedtls_pk_free(&pk); return -1; }
  memcpy(buf, in, in_len);
  buf[in_len] = '\0';
  size_t parse_len = is_pem ? in_len + 1 : in_len;
  int rc = mbedtls_pk_parse_key(&pk, buf, parse_len, NULL, 0, jex_rng_cb, NULL);
  free(buf);
  if (rc == 0 && mbedtls_pk_get_type(&pk) != MBEDTLS_PK_RSA) rc = -2;
  if (rc == 0) rc = export_pk_der(&pk, 1, 0, pkcs8_out, pkcs8_len);
  if (rc == 0 && spki_out) {
    rc = export_pk_der(&pk, 0, 0, spki_out, spki_len);
    if (rc != 0) { free(*pkcs8_out); *pkcs8_out = NULL; }
  }
  if (rc == 0) {
    *bits_out = (int)mbedtls_pk_get_bitlen(&pk);
    *exp_out = rsa_get_exponent(mbedtls_pk_rsa(pk));
  }
  mbedtls_pk_free(&pk);
  return rc;
}

int jex_rsa_export(const uint8_t *der, size_t der_len,
                   int is_priv, int is_pkcs1, int is_pem,
                   uint8_t **out, size_t *out_len) {
  mbedtls_pk_context pk;
  mbedtls_pk_init(&pk);
  int rc = is_priv
               ? mbedtls_pk_parse_key(&pk, der, der_len, NULL, 0, jex_rng_cb, NULL)
               : mbedtls_pk_parse_public_key(&pk, der, der_len);
  if (rc != 0) { mbedtls_pk_free(&pk); return rc; }
  uint8_t *raw = NULL;
  size_t raw_len = 0;
  rc = export_pk_der(&pk, is_priv, is_pkcs1, &raw, &raw_len);
  mbedtls_pk_free(&pk);
  if (rc != 0) return rc;
  if (!is_pem) {
    *out = raw;
    *out_len = raw_len;
    return 0;
  }
  const char *hdr = is_priv
                        ? (is_pkcs1 ? "-----BEGIN RSA PRIVATE KEY-----\n" : "-----BEGIN PRIVATE KEY-----\n")
                        : (is_pkcs1 ? "-----BEGIN RSA PUBLIC KEY-----\n" : "-----BEGIN PUBLIC KEY-----\n");
  const char *ftr = is_priv
                        ? (is_pkcs1 ? "-----END RSA PRIVATE KEY-----\n" : "-----END PRIVATE KEY-----\n")
                        : (is_pkcs1 ? "-----END RSA PUBLIC KEY-----\n" : "-----END PUBLIC KEY-----\n");
  rc = encode_pem(hdr, ftr, raw, raw_len, out, out_len);
  free(raw);
  return rc;
}

int jex_rsa_sign(const uint8_t *priv_der, size_t priv_len,
                 int md_id, int is_pss, int salt_len,
                 const uint8_t *hash, size_t hash_len,
                 uint8_t **sig_out, size_t *sig_len) {
  if (jex_ensure_rng() != 0) return -1;
  mbedtls_md_type_t md = map_md(md_id);
  if (md == MBEDTLS_MD_NONE) return -2;
  mbedtls_pk_context pk;
  mbedtls_pk_init(&pk);
  int rc = mbedtls_pk_parse_key(&pk, priv_der, priv_len, NULL, 0, jex_rng_cb, NULL);
  if (rc != 0 || mbedtls_pk_get_type(&pk) != MBEDTLS_PK_RSA) { mbedtls_pk_free(&pk); return -3; }
  mbedtls_rsa_context *rsa = mbedtls_pk_rsa(pk);
  size_t klen = mbedtls_rsa_get_len(rsa);
  uint8_t *sig = (uint8_t *)malloc(klen);
  if (!sig) { mbedtls_pk_free(&pk); return -4; }
  if (is_pss) {
    mbedtls_rsa_set_padding(rsa, MBEDTLS_RSA_PKCS_V21, md);
    int eff_salt = salt_len;
    if (salt_len == -1) eff_salt = (int)hash_len;
    else if (salt_len <= -2) {
      int max_s = (int)klen - (int)hash_len - 2;
      eff_salt = max_s > 0 ? max_s : 0;
    }
    rc = mbedtls_rsa_rsassa_pss_sign_ext(rsa, jex_rng_cb, NULL, md,
                                         (unsigned int)hash_len, hash, (size_t)eff_salt, sig);
  } else {
    mbedtls_rsa_set_padding(rsa, MBEDTLS_RSA_PKCS_V15, md);
    rc = mbedtls_rsa_rsassa_pkcs1_v15_sign(rsa, jex_rng_cb, NULL, md,
                                           (unsigned int)hash_len, hash, sig);
  }
  mbedtls_pk_free(&pk);
  if (rc != 0) { free(sig); return rc; }
  *sig_out = sig;
  *sig_len = klen;
  return 0;
}

int jex_rsa_verify(const uint8_t *pub_der, size_t pub_len, int is_priv,
                   int md_id, int is_pss, int salt_len,
                   const uint8_t *hash, size_t hash_len,
                   const uint8_t *sig, size_t sig_len) {
  mbedtls_md_type_t md = map_md(md_id);
  if (md == MBEDTLS_MD_NONE) return -2;
  mbedtls_pk_context pk;
  mbedtls_pk_init(&pk);
  int rc = is_priv
               ? mbedtls_pk_parse_key(&pk, pub_der, pub_len, NULL, 0, jex_rng_cb, NULL)
               : mbedtls_pk_parse_public_key(&pk, pub_der, pub_len);
  if (rc != 0 || mbedtls_pk_get_type(&pk) != MBEDTLS_PK_RSA) { mbedtls_pk_free(&pk); return -3; }
  mbedtls_rsa_context *rsa = mbedtls_pk_rsa(pk);
  if (sig_len != mbedtls_rsa_get_len(rsa)) { mbedtls_pk_free(&pk); return 0; }
  if (is_pss) {
    mbedtls_rsa_set_padding(rsa, MBEDTLS_RSA_PKCS_V21, md);
    int eff_salt = salt_len == -1 ? (int)hash_len
                                  : (salt_len <= -2 ? MBEDTLS_RSA_SALT_LEN_ANY : salt_len);
    rc = mbedtls_rsa_rsassa_pss_verify_ext(rsa, md, (unsigned int)hash_len, hash,
                                           md, eff_salt, sig);
  } else {
    mbedtls_rsa_set_padding(rsa, MBEDTLS_RSA_PKCS_V15, md);
    rc = mbedtls_rsa_rsassa_pkcs1_v15_verify(rsa, md, (unsigned int)hash_len, hash, sig);
  }
  mbedtls_pk_free(&pk);
  return rc == 0 ? 1 : 0;
}

// padding: 1=PKCS1_V15, 4=OAEP
int jex_rsa_pub_encrypt(const uint8_t *der, size_t der_len, int is_priv,
                        int padding, int oaep_md_id,
                        const uint8_t *label, size_t label_len,
                        const uint8_t *in, size_t in_len,
                        uint8_t **out, size_t *out_len) {
  if (jex_ensure_rng() != 0) return -1;
  mbedtls_pk_context pk;
  mbedtls_pk_init(&pk);
  int rc = is_priv
               ? mbedtls_pk_parse_key(&pk, der, der_len, NULL, 0, jex_rng_cb, NULL)
               : mbedtls_pk_parse_public_key(&pk, der, der_len);
  if (rc != 0 || mbedtls_pk_get_type(&pk) != MBEDTLS_PK_RSA) { mbedtls_pk_free(&pk); return -3; }
  mbedtls_rsa_context *rsa = mbedtls_pk_rsa(pk);
  size_t klen = mbedtls_rsa_get_len(rsa);
  uint8_t *buf = (uint8_t *)malloc(klen);
  if (!buf) { mbedtls_pk_free(&pk); return -4; }
  if (padding == 1) {
    mbedtls_rsa_set_padding(rsa, MBEDTLS_RSA_PKCS_V15, MBEDTLS_MD_NONE);
    rc = mbedtls_rsa_rsaes_pkcs1_v15_encrypt(rsa, jex_rng_cb, NULL, in_len, in, buf);
  } else {
    mbedtls_md_type_t md = map_md(oaep_md_id);
    if (md == MBEDTLS_MD_NONE) md = MBEDTLS_MD_SHA1;
    mbedtls_rsa_set_padding(rsa, MBEDTLS_RSA_PKCS_V21, md);
    rc = mbedtls_rsa_rsaes_oaep_encrypt(rsa, jex_rng_cb, NULL, label, label_len, in_len, in, buf);
  }
  mbedtls_pk_free(&pk);
  if (rc != 0) { free(buf); return rc; }
  *out = buf;
  *out_len = klen;
  return 0;
}

int jex_rsa_priv_decrypt(const uint8_t *priv_der, size_t priv_len,
                         int padding, int oaep_md_id,
                         const uint8_t *label, size_t label_len,
                         const uint8_t *in, size_t in_len,
                         uint8_t **out, size_t *out_len) {
  if (jex_ensure_rng() != 0) return -1;
  mbedtls_pk_context pk;
  mbedtls_pk_init(&pk);
  int rc = mbedtls_pk_parse_key(&pk, priv_der, priv_len, NULL, 0, jex_rng_cb, NULL);
  if (rc != 0 || mbedtls_pk_get_type(&pk) != MBEDTLS_PK_RSA) { mbedtls_pk_free(&pk); return -3; }
  mbedtls_rsa_context *rsa = mbedtls_pk_rsa(pk);
  size_t klen = mbedtls_rsa_get_len(rsa);
  if (in_len != klen) { mbedtls_pk_free(&pk); return -5; }
  uint8_t *buf = (uint8_t *)malloc(klen);
  if (!buf) { mbedtls_pk_free(&pk); return -4; }
  size_t olen = 0;
  if (padding == 1) {
    mbedtls_rsa_set_padding(rsa, MBEDTLS_RSA_PKCS_V15, MBEDTLS_MD_NONE);
    rc = mbedtls_rsa_rsaes_pkcs1_v15_decrypt(rsa, jex_rng_cb, NULL, &olen, in, buf, klen);
  } else {
    mbedtls_md_type_t md = map_md(oaep_md_id);
    if (md == MBEDTLS_MD_NONE) md = MBEDTLS_MD_SHA1;
    mbedtls_rsa_set_padding(rsa, MBEDTLS_RSA_PKCS_V21, md);
    rc = mbedtls_rsa_rsaes_oaep_decrypt(rsa, jex_rng_cb, NULL, label, label_len, &olen, in, buf, klen);
  }
  mbedtls_pk_free(&pk);
  if (rc != 0) { free(buf); return rc; }
  *out = buf;
  *out_len = olen;
  return 0;
}

// OpenSSL-compatible RSA_PKCS1_PADDING privateEncrypt / publicDecrypt (Block Type 1).
int jex_rsa_priv_encrypt(const uint8_t *priv_der, size_t priv_len,
                         const uint8_t *in, size_t in_len,
                         uint8_t **out, size_t *out_len) {
  if (jex_ensure_rng() != 0) return -1;
  mbedtls_pk_context pk;
  mbedtls_pk_init(&pk);
  int rc = mbedtls_pk_parse_key(&pk, priv_der, priv_len, NULL, 0, jex_rng_cb, NULL);
  if (rc != 0 || mbedtls_pk_get_type(&pk) != MBEDTLS_PK_RSA) { mbedtls_pk_free(&pk); return -3; }
  mbedtls_rsa_context *rsa = mbedtls_pk_rsa(pk);
  size_t klen = mbedtls_rsa_get_len(rsa);
  if (in_len + 11 > klen) { mbedtls_pk_free(&pk); return -5; }
  uint8_t *em = (uint8_t *)malloc(klen);
  uint8_t *buf = (uint8_t *)malloc(klen);
  if (!em || !buf) { free(em); free(buf); mbedtls_pk_free(&pk); return -4; }
  em[0] = 0x00;
  em[1] = 0x01;
  size_t ps = klen - in_len - 3;
  memset(em + 2, 0xff, ps);
  em[2 + ps] = 0x00;
  memcpy(em + 3 + ps, in, in_len);
  rc = mbedtls_rsa_private(rsa, jex_rng_cb, NULL, em, buf);
  free(em);
  mbedtls_pk_free(&pk);
  if (rc != 0) { free(buf); return rc; }
  *out = buf;
  *out_len = klen;
  return 0;
}

int jex_rsa_pub_decrypt(const uint8_t *der, size_t der_len, int is_priv,
                        const uint8_t *in, size_t in_len,
                        uint8_t **out, size_t *out_len) {
  mbedtls_pk_context pk;
  mbedtls_pk_init(&pk);
  int rc = is_priv
               ? mbedtls_pk_parse_key(&pk, der, der_len, NULL, 0, jex_rng_cb, NULL)
               : mbedtls_pk_parse_public_key(&pk, der, der_len);
  if (rc != 0 || mbedtls_pk_get_type(&pk) != MBEDTLS_PK_RSA) { mbedtls_pk_free(&pk); return -3; }
  mbedtls_rsa_context *rsa = mbedtls_pk_rsa(pk);
  size_t klen = mbedtls_rsa_get_len(rsa);
  if (in_len != klen) { mbedtls_pk_free(&pk); return -5; }
  uint8_t *em = (uint8_t *)malloc(klen);
  if (!em) { mbedtls_pk_free(&pk); return -4; }
  rc = mbedtls_rsa_public(rsa, in, em);
  mbedtls_pk_free(&pk);
  if (rc != 0 || em[0] != 0x00 || em[1] != 0x01) { free(em); return -6; }
  size_t i = 2;
  while (i < klen && em[i] == 0xff) i++;
  if (i < 10 || i >= klen || em[i] != 0x00) { free(em); return -6; }
  size_t plen = klen - i - 1;
  uint8_t *buf = (uint8_t *)malloc(plen > 0 ? plen : 1);
  if (!buf) { free(em); return -4; }
  if (plen > 0) memcpy(buf, em + i + 1, plen);
  free(em);
  *out = buf;
  *out_len = plen;
  return 0;
}

// ---- TLS Server & ALPN Client ----
typedef int (*jex_tls_send_fn)(void *ctx, const uint8_t *buf, size_t len);
typedef int (*jex_tls_recv_fn)(void *ctx, uint8_t *buf, size_t len);

typedef struct {
  mbedtls_ssl_config conf;
  mbedtls_x509_crt cert;
  mbedtls_pk_context pkey;
  char *alpn_buf;
  const char *alpn_list[8];
} JexTlsCfg;

typedef struct {
  mbedtls_ssl_context ssl;
  jex_tls_send_fn send_fn;
  jex_tls_recv_fn recv_fn;
  void *io_ctx;
  uint8_t ip_bytes[16];
  size_t ip_len;
} JexTlsConn;

static size_t parse_ipv4_lit(const char *s, uint8_t out[4]) {
  unsigned int parts[4] = {0, 0, 0, 0};
  int idx = 0;
  const char *p = s;
  if (!p || !*p) return 0;
  while (*p && idx < 4) {
    if (*p < '0' || *p > '9') return 0;
    unsigned int v = 0;
    while (*p >= '0' && *p <= '9') {
      v = v * 10 + (unsigned int)(*p - '0');
      if (v > 255) return 0;
      p++;
    }
    parts[idx++] = v;
    if (*p == '.') { p++; if (!*p) return 0; }
    else if (*p != '\0') return 0;
  }
  if (idx != 4 || *p != '\0') return 0;
  for (int i = 0; i < 4; i++) out[i] = (uint8_t)parts[i];
  return 4;
}

static int jex_ip_verify_cb(void *ctx, mbedtls_x509_crt *crt, int depth, uint32_t *flags) {
  JexTlsConn *conn = (JexTlsConn *)ctx;
  if (depth != 0 || conn->ip_len == 0 || !(*flags & MBEDTLS_X509_BADCERT_CN_MISMATCH)) return 0;
  for (const mbedtls_x509_sequence *cur = &crt->subject_alt_names; cur != NULL; cur = cur->next) {
    if ((cur->buf.tag & 0x1f) == 7 && cur->buf.len == conn->ip_len &&
        memcmp(cur->buf.p, conn->ip_bytes, conn->ip_len) == 0) {
      *flags &= ~(uint32_t)MBEDTLS_X509_BADCERT_CN_MISMATCH;
      break;
    }
  }
  return 0;
}

static void parse_alpn(JexTlsCfg *c, const char *alpn_csv) {
  if (!alpn_csv || !alpn_csv[0]) return;
  size_t n = strlen(alpn_csv);
  c->alpn_buf = (char *)malloc(n + 1);
  if (!c->alpn_buf) return;
  memcpy(c->alpn_buf, alpn_csv, n + 1);
  size_t idx = 0;
  char *p = c->alpn_buf;
  while (*p && idx < 7) {
    c->alpn_list[idx++] = p;
    char *comma = strchr(p, ',');
    if (!comma) break;
    *comma = '\0';
    p = comma + 1;
  }
  c->alpn_list[idx] = NULL;
  if (idx > 0) mbedtls_ssl_conf_alpn_protocols(&c->conf, c->alpn_list);
}

void *jex_tls_srv_cfg_new(const uint8_t *cert_pem, size_t cert_len,
                          const uint8_t *key_pem, size_t key_len,
                          const char *alpn_csv) {
  if (jex_ensure_rng() != 0) return NULL;
  JexTlsCfg *c = (JexTlsCfg *)calloc(1, sizeof(JexTlsCfg));
  if (!c) return NULL;
  mbedtls_ssl_config_init(&c->conf);
  mbedtls_x509_crt_init(&c->cert);
  mbedtls_pk_init(&c->pkey);
  uint8_t *cbuf = (uint8_t *)malloc(cert_len + 1);
  uint8_t *kbuf = (uint8_t *)malloc(key_len + 1);
  if (!cbuf || !kbuf) { free(cbuf); free(kbuf); goto fail; }
  memcpy(cbuf, cert_pem, cert_len); cbuf[cert_len] = '\0';
  memcpy(kbuf, key_pem, key_len); kbuf[key_len] = '\0';
  int rc = mbedtls_x509_crt_parse(&c->cert, cbuf, cert_len + 1);
  if (rc == 0) rc = mbedtls_pk_parse_key(&c->pkey, kbuf, key_len + 1, NULL, 0, jex_rng_cb, NULL);
  free(cbuf);
  free(kbuf);
  if (rc != 0) goto fail;
  rc = mbedtls_ssl_config_defaults(&c->conf, MBEDTLS_SSL_IS_SERVER,
                                   MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT);
  if (rc != 0) goto fail;
  mbedtls_ssl_conf_rng(&c->conf, jex_rng_cb, NULL);
  rc = mbedtls_ssl_conf_own_cert(&c->conf, &c->cert, &c->pkey);
  if (rc != 0) goto fail;
  parse_alpn(c, alpn_csv);
  return c;
fail:
  mbedtls_x509_crt_free(&c->cert);
  mbedtls_pk_free(&c->pkey);
  mbedtls_ssl_config_free(&c->conf);
  free(c->alpn_buf);
  free(c);
  return NULL;
}

void *jex_tls_cli_cfg_new(const uint8_t *ca_pem, size_t ca_len,
                          int verify_peer, const char *alpn_csv) {
  if (jex_ensure_rng() != 0) return NULL;
  JexTlsCfg *c = (JexTlsCfg *)calloc(1, sizeof(JexTlsCfg));
  if (!c) return NULL;
  mbedtls_ssl_config_init(&c->conf);
  mbedtls_x509_crt_init(&c->cert);
  mbedtls_pk_init(&c->pkey);
  int rc = mbedtls_ssl_config_defaults(&c->conf, MBEDTLS_SSL_IS_CLIENT,
                                       MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT);
  if (rc != 0) goto fail;
  mbedtls_ssl_conf_rng(&c->conf, jex_rng_cb, NULL);
  if (verify_peer && ca_pem && ca_len > 0) {
    uint8_t *cbuf = (uint8_t *)malloc(ca_len + 1);
    if (!cbuf) goto fail;
    memcpy(cbuf, ca_pem, ca_len); cbuf[ca_len] = '\0';
    rc = mbedtls_x509_crt_parse(&c->cert, cbuf, ca_len + 1);
    free(cbuf);
    if (rc != 0) goto fail;
    mbedtls_ssl_conf_ca_chain(&c->conf, &c->cert, NULL);
    mbedtls_ssl_conf_authmode(&c->conf, MBEDTLS_SSL_VERIFY_REQUIRED);
  } else {
    mbedtls_ssl_conf_authmode(&c->conf, MBEDTLS_SSL_VERIFY_NONE);
  }
  parse_alpn(c, alpn_csv);
  return c;
fail:
  mbedtls_x509_crt_free(&c->cert);
  mbedtls_pk_free(&c->pkey);
  mbedtls_ssl_config_free(&c->conf);
  free(c->alpn_buf);
  free(c);
  return NULL;
}

void jex_tls_cfg_free(void *ptr) {
  if (!ptr) return;
  JexTlsCfg *c = (JexTlsCfg *)ptr;
  mbedtls_x509_crt_free(&c->cert);
  mbedtls_pk_free(&c->pkey);
  mbedtls_ssl_config_free(&c->conf);
  free(c->alpn_buf);
  free(c);
}

static int bio_send(void *ctx, const unsigned char *buf, size_t len) {
  JexTlsConn *conn = (JexTlsConn *)ctx;
  int n = conn->send_fn(conn->io_ctx, buf, len);
  if (n < 0) return MBEDTLS_ERR_SSL_INTERNAL_ERROR;
  return n;
}

static int bio_recv(void *ctx, unsigned char *buf, size_t len) {
  JexTlsConn *conn = (JexTlsConn *)ctx;
  int n = conn->recv_fn(conn->io_ctx, buf, len);
  if (n == 0) return MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY;
  if (n == -2) return MBEDTLS_ERR_SSL_WANT_READ;
  if (n < 0) return MBEDTLS_ERR_SSL_INTERNAL_ERROR;
  return n;
}

void *jex_tls_conn_new(void *cfg_ptr, const char *sni_host,
                       jex_tls_send_fn send_fn, jex_tls_recv_fn recv_fn, void *io_ctx) {
  JexTlsCfg *c = (JexTlsCfg *)cfg_ptr;
  JexTlsConn *conn = (JexTlsConn *)calloc(1, sizeof(JexTlsConn));
  if (!conn) return NULL;
  mbedtls_ssl_init(&conn->ssl);
  if (mbedtls_ssl_setup(&conn->ssl, &c->conf) != 0) {
    mbedtls_ssl_free(&conn->ssl);
    free(conn);
    return NULL;
  }
  if (sni_host && sni_host[0]) {
    conn->ip_len = parse_ipv4_lit(sni_host, conn->ip_bytes);
    if (conn->ip_len > 0) {
      mbedtls_ssl_set_verify(&conn->ssl, jex_ip_verify_cb, conn);
    }
    mbedtls_ssl_set_hostname(&conn->ssl, sni_host);
  }
  conn->send_fn = send_fn;
  conn->recv_fn = recv_fn;
  conn->io_ctx = io_ctx;
  mbedtls_ssl_set_bio(&conn->ssl, conn, bio_send, bio_recv, NULL);
  return conn;
}

int jex_tls_conn_handshake(void *ptr) {
  JexTlsConn *conn = (JexTlsConn *)ptr;
  int rc;
  while ((rc = mbedtls_ssl_handshake(&conn->ssl)) != 0) {
    if (rc != MBEDTLS_ERR_SSL_WANT_READ && rc != MBEDTLS_ERR_SSL_WANT_WRITE &&
        rc != MBEDTLS_ERR_SSL_RECEIVED_NEW_SESSION_TICKET) {
      return rc;
    }
  }
  return 0;
}

int jex_tls_conn_read(void *ptr, uint8_t *buf, size_t len) {
  JexTlsConn *conn = (JexTlsConn *)ptr;
  int rc;
  while (1) {
    rc = mbedtls_ssl_read(&conn->ssl, buf, len);
    if (rc == MBEDTLS_ERR_SSL_WANT_READ || rc == MBEDTLS_ERR_SSL_WANT_WRITE ||
        rc == MBEDTLS_ERR_SSL_RECEIVED_NEW_SESSION_TICKET) {
      continue;
    }
    if (rc == MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY || rc == 0) return 0;
    return rc;
  }
}

int jex_tls_conn_read_once(void *ptr, uint8_t *buf, size_t len) {
  JexTlsConn *conn = (JexTlsConn *)ptr;
  while (1) {
    int rc = mbedtls_ssl_read(&conn->ssl, buf, len);
    if (rc == MBEDTLS_ERR_SSL_RECEIVED_NEW_SESSION_TICKET) continue;
    if (rc == MBEDTLS_ERR_SSL_WANT_READ || rc == MBEDTLS_ERR_SSL_WANT_WRITE) return -2;
    if (rc == MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY || rc == 0) return 0;
    return rc < 0 ? -1 : rc;
  }
}

size_t jex_tls_conn_pending(void *ptr) {
  if (!ptr) return 0;
  return mbedtls_ssl_get_bytes_avail(&((JexTlsConn *)ptr)->ssl);
}

int jex_tls_conn_write(void *ptr, const uint8_t *buf, size_t len) {
  JexTlsConn *conn = (JexTlsConn *)ptr;
  size_t off = 0;
  while (off < len) {
    int rc = mbedtls_ssl_write(&conn->ssl, buf + off, len - off);
    if (rc == MBEDTLS_ERR_SSL_WANT_READ || rc == MBEDTLS_ERR_SSL_WANT_WRITE) continue;
    if (rc <= 0) return rc < 0 ? rc : -1;
    off += (size_t)rc;
  }
  return (int)off;
}

void jex_tls_conn_close(void *ptr) {
  if (!ptr) return;
  mbedtls_ssl_close_notify(&((JexTlsConn *)ptr)->ssl);
}

const char *jex_tls_conn_alpn(void *ptr) {
  if (!ptr) return NULL;
  return mbedtls_ssl_get_alpn_protocol(&((JexTlsConn *)ptr)->ssl);
}

const char *jex_tls_conn_protocol(void *ptr) {
  if (!ptr) return "TLSv1.3";
  return mbedtls_ssl_get_version(&((JexTlsConn *)ptr)->ssl);
}

void jex_tls_conn_free(void *ptr) {
  if (!ptr) return;
  JexTlsConn *conn = (JexTlsConn *)ptr;
  mbedtls_ssl_free(&conn->ssl);
  free(conn);
}

// ---- PKCS#12 KDF, MAC Verification, PBES2 & PKCS#12-PBE Decryption ----
// Return codes: 0=ok, -1=internal/oom, -2=unsupported alg, -3=bad format, -4=bad decrypt, -5=mac fail.

static int p12_utf8_to_bmp(const uint8_t *utf8, size_t len, int null_term_empty,
                           uint8_t **out, size_t *out_len) {
  if (len == 0) {
    if (!null_term_empty) {
      *out = NULL;
      *out_len = 0;
      return 0;
    }
    uint8_t *buf = (uint8_t *)calloc(1, 2);
    if (!buf) return -1;
    *out = buf;
    *out_len = 2;
    return 0;
  }
  uint8_t *buf = (uint8_t *)malloc(len * 2 + 2);
  if (!buf) return -1;
  size_t pos = 0;
  for (size_t i = 0; i < len;) {
    uint32_t cp = utf8[i];
    if (cp < 0x80) {
      i += 1;
    } else if ((cp & 0xe0) == 0xc0 && i + 1 < len && (utf8[i + 1] & 0xc0) == 0x80) {
      cp = ((cp & 0x1f) << 6) | (uint32_t)(utf8[i + 1] & 0x3f);
      i += 2;
    } else if ((cp & 0xf0) == 0xe0 && i + 2 < len &&
               (utf8[i + 1] & 0xc0) == 0x80 && (utf8[i + 2] & 0xc0) == 0x80) {
      cp = ((cp & 0x0f) << 12) | ((uint32_t)(utf8[i + 1] & 0x3f) << 6) |
           (uint32_t)(utf8[i + 2] & 0x3f);
      i += 3;
    } else if ((cp & 0xf8) == 0xf0 && i + 3 < len &&
               (utf8[i + 1] & 0xc0) == 0x80 && (utf8[i + 2] & 0xc0) == 0x80 &&
               (utf8[i + 3] & 0xc0) == 0x80) {
      cp = ((cp & 0x07) << 18) | ((uint32_t)(utf8[i + 1] & 0x3f) << 12) |
           ((uint32_t)(utf8[i + 2] & 0x3f) << 6) | (uint32_t)(utf8[i + 3] & 0x3f);
      i += 4;
    } else {
      i += 1;
    }
    if (cp <= 0xffff) {
      buf[pos++] = (uint8_t)((cp >> 8) & 0xff);
      buf[pos++] = (uint8_t)(cp & 0xff);
    } else if (cp <= 0x10ffff) {
      uint32_t u = cp - 0x10000;
      uint16_t hi = (uint16_t)(0xd800 | (u >> 10));
      uint16_t lo = (uint16_t)(0xdc00 | (u & 0x3ff));
      buf[pos++] = (uint8_t)(hi >> 8);
      buf[pos++] = (uint8_t)(hi & 0xff);
      buf[pos++] = (uint8_t)(lo >> 8);
      buf[pos++] = (uint8_t)(lo & 0xff);
    }
  }
  buf[pos++] = 0;
  buf[pos++] = 0;
  *out = buf;
  *out_len = pos;
  return 0;
}

static int p12_kdf(mbedtls_md_type_t md_type, uint8_t id, uint32_t iter,
                   const uint8_t *salt, size_t salt_len,
                   const uint8_t *bmp, size_t bmp_len,
                   uint8_t *out, size_t out_len) {
  const mbedtls_md_info_t *md_info = mbedtls_md_info_from_type(md_type);
  if (!md_info) return -2;
  if (iter == 0) return -3;
  size_t u = mbedtls_md_get_size(md_info);
  size_t v = (u <= 32) ? 64 : 128;
  size_t s_len = salt_len > 0 ? v * ((salt_len + v - 1) / v) : 0;
  size_t p_len = bmp_len > 0 ? v * ((bmp_len + v - 1) / v) : 0;
  size_t i_len = s_len + p_len;
  uint8_t *ibuf = i_len > 0 ? (uint8_t *)malloc(i_len) : NULL;
  if (i_len > 0 && !ibuf) return -1;
  for (size_t k = 0; k < s_len; k++) ibuf[k] = salt[k % salt_len];
  for (size_t k = 0; k < p_len; k++) ibuf[s_len + k] = bmp[k % bmp_len];
  uint8_t d_blk[128], b_blk[128], a_buf[MBEDTLS_MD_MAX_SIZE];
  memset(d_blk, id, v);
  mbedtls_md_context_t ctx;
  mbedtls_md_init(&ctx);
  int rc = mbedtls_md_setup(&ctx, md_info, 0);
  size_t pos = 0;
  while (rc == 0 && pos < out_len) {
    rc = mbedtls_md_starts(&ctx);
    if (rc == 0) rc = mbedtls_md_update(&ctx, d_blk, v);
    if (rc == 0 && i_len > 0) rc = mbedtls_md_update(&ctx, ibuf, i_len);
    if (rc == 0) rc = mbedtls_md_finish(&ctx, a_buf);
    for (uint32_t r = 1; rc == 0 && r < iter; r++) {
      rc = mbedtls_md(md_info, a_buf, u, a_buf);
    }
    if (rc != 0) break;
    size_t take = (out_len - pos < u) ? (out_len - pos) : u;
    memcpy(out + pos, a_buf, take);
    pos += take;
    if (pos >= out_len) break;
    for (size_t k = 0; k < v; k++) b_blk[k] = a_buf[k % u];
    for (size_t j = 0; j < i_len; j += v) {
      unsigned int carry = 1;
      for (size_t k = v; k > 0; k--) {
        carry += (unsigned int)ibuf[j + k - 1] + (unsigned int)b_blk[k - 1];
        ibuf[j + k - 1] = (uint8_t)(carry & 0xff);
        carry >>= 8;
      }
    }
  }
  mbedtls_md_free(&ctx);
  mbedtls_platform_zeroize(a_buf, sizeof(a_buf));
  mbedtls_platform_zeroize(b_blk, sizeof(b_blk));
  if (ibuf) {
    mbedtls_platform_zeroize(ibuf, i_len);
    free(ibuf);
  }
  return rc == 0 ? 0 : -1;
}

static int p12_mac_check_once(const mbedtls_md_info_t *md_info, mbedtls_md_type_t md,
                              uint32_t iter, const uint8_t *salt, size_t salt_len,
                              const uint8_t *bmp, size_t bmp_len,
                              const uint8_t *data, size_t data_len,
                              const uint8_t *expected, size_t md_size) {
  uint8_t key[MBEDTLS_MD_MAX_SIZE], mac[MBEDTLS_MD_MAX_SIZE];
  int rc = p12_kdf(md, 3, iter, salt, salt_len, bmp, bmp_len, key, md_size);
  if (rc == 0 && mbedtls_md_hmac(md_info, key, md_size, data, data_len, mac) != 0) rc = -1;
  uint8_t diff = 0;
  if (rc == 0) {
    for (size_t i = 0; i < md_size; i++) diff |= mac[i] ^ expected[i];
  }
  mbedtls_platform_zeroize(key, sizeof(key));
  mbedtls_platform_zeroize(mac, sizeof(mac));
  return rc != 0 ? rc : (diff == 0 ? 0 : -5);
}

int jex_p12_mac_verify(int md_id, uint32_t iter,
                       const uint8_t *salt, size_t salt_len,
                       const uint8_t *pwd, size_t pwd_len,
                       const uint8_t *data, size_t data_len,
                       const uint8_t *expected, size_t expected_len) {
  if (jex_ensure_rng() != 0) return -1;
  mbedtls_md_type_t md = map_md(md_id);
  const mbedtls_md_info_t *md_info = mbedtls_md_info_from_type(md);
  if (!md_info) return -2;
  size_t md_size = mbedtls_md_get_size(md_info);
  if (expected_len != md_size) return -5;
  uint8_t *bmp = NULL;
  size_t bmp_len = 0;
  if (p12_utf8_to_bmp(pwd, pwd_len, 1, &bmp, &bmp_len) != 0) return -1;
  int rc = p12_mac_check_once(md_info, md, iter, salt, salt_len, bmp, bmp_len,
                              data, data_len, expected, md_size);
  if (bmp) {
    mbedtls_platform_zeroize(bmp, bmp_len);
    free(bmp);
  }
  if (rc == -5 && pwd_len == 0) {
    rc = p12_mac_check_once(md_info, md, iter, salt, salt_len, NULL, 0,
                            data, data_len, expected, md_size);
  }
  return rc;
}

int jex_p12_pbes2_decrypt(const uint8_t *params, size_t params_len,
                          const uint8_t *pwd, size_t pwd_len,
                          const uint8_t *ct, size_t ct_len,
                          uint8_t **out, size_t *out_len) {
  if (jex_ensure_rng() != 0) return -1;
  if (!params || params_len == 0) return -3;
  if (!ct || ct_len == 0) return -4;
  size_t cap = ct_len + 16;
  uint8_t *buf = (uint8_t *)malloc(cap);
  if (!buf) return -1;
  mbedtls_asn1_buf pbuf;
  pbuf.tag = MBEDTLS_ASN1_CONSTRUCTED | MBEDTLS_ASN1_SEQUENCE;
  pbuf.p = (unsigned char *)params;
  pbuf.len = params_len;
  static const unsigned char empty_pwd[1] = {0};
  const unsigned char *p = (pwd && pwd_len > 0) ? pwd : empty_pwd;
  size_t olen = 0;
  int rc = mbedtls_pkcs5_pbes2_ext(&pbuf, MBEDTLS_PKCS5_DECRYPT, p, pwd_len,
                                   ct, ct_len, buf, cap, &olen);
  if (rc == 0) {
    *out = buf;
    *out_len = olen;
    return 0;
  }
  mbedtls_platform_zeroize(buf, cap);
  free(buf);
  if (rc == MBEDTLS_ERR_PKCS5_FEATURE_UNAVAILABLE) return -2;
  if (rc == MBEDTLS_ERR_PKCS5_PASSWORD_MISMATCH) return -4;
  return -3;
}

static int p12_pbe_decrypt_once(const mbedtls_cipher_info_t *ci, mbedtls_md_type_t md,
                                uint32_t iter, const uint8_t *salt, size_t salt_len,
                                const uint8_t *bmp, size_t bmp_len,
                                const uint8_t *ct, size_t ct_len,
                                uint8_t *out, size_t *out_len) {
  size_t key_len = mbedtls_cipher_info_get_key_bitlen(ci) / 8;
  size_t iv_len = mbedtls_cipher_info_get_iv_size(ci);
  uint8_t key[32], iv[32];
  if (key_len > sizeof(key) || iv_len > sizeof(iv)) return -2;
  int rc = p12_kdf(md, 1, iter, salt, salt_len, bmp, bmp_len, key, key_len);
  if (rc == 0 && iv_len > 0) rc = p12_kdf(md, 2, iter, salt, salt_len, bmp, bmp_len, iv, iv_len);
  if (rc == 0) {
    mbedtls_cipher_context_t cctx;
    mbedtls_cipher_init(&cctx);
    int crc = mbedtls_cipher_setup(&cctx, ci);
    if (crc == 0) crc = mbedtls_cipher_setkey(&cctx, key, (int)(key_len * 8), MBEDTLS_DECRYPT);
    if (crc == 0) crc = mbedtls_cipher_set_padding_mode(&cctx, MBEDTLS_PADDING_PKCS7);
    if (crc == 0) crc = mbedtls_cipher_crypt(&cctx, iv, iv_len, ct, ct_len, out, out_len);
    mbedtls_cipher_free(&cctx);
    if (crc != 0) rc = -4;
  }
  mbedtls_platform_zeroize(key, sizeof(key));
  mbedtls_platform_zeroize(iv, sizeof(iv));
  return rc;
}

int jex_p12_pbe_decrypt(int cipher_id, int md_id, uint32_t iter,
                        const uint8_t *salt, size_t salt_len,
                        const uint8_t *pwd, size_t pwd_len,
                        const uint8_t *ct, size_t ct_len,
                        uint8_t **out, size_t *out_len) {
  if (jex_ensure_rng() != 0) return -1;
  mbedtls_md_type_t md = map_md(md_id);
  mbedtls_cipher_type_t ctype = MBEDTLS_CIPHER_NONE;
  if (cipher_id == 1) ctype = MBEDTLS_CIPHER_DES_EDE3_CBC;
  else if (cipher_id == 2) ctype = MBEDTLS_CIPHER_DES_EDE_CBC;
  else if (cipher_id == 3) ctype = MBEDTLS_CIPHER_DES_CBC;
  const mbedtls_cipher_info_t *ci = mbedtls_cipher_info_from_type(ctype);
  if (!ci || md == MBEDTLS_MD_NONE) return -2;
  if (!ct || ct_len == 0) return -4;
  size_t cap = ct_len + 16;
  uint8_t *buf = (uint8_t *)malloc(cap);
  if (!buf) return -1;
  uint8_t *bmp = NULL;
  size_t bmp_len = 0;
  if (p12_utf8_to_bmp(pwd, pwd_len, 1, &bmp, &bmp_len) != 0) {
    free(buf);
    return -1;
  }
  size_t olen = 0;
  int rc = p12_pbe_decrypt_once(ci, md, iter, salt, salt_len, bmp, bmp_len, ct, ct_len, buf, &olen);
  if (bmp) {
    mbedtls_platform_zeroize(bmp, bmp_len);
    free(bmp);
  }
  if (rc == -4 && pwd_len == 0) {
    olen = 0;
    rc = p12_pbe_decrypt_once(ci, md, iter, salt, salt_len, NULL, 0, ct, ct_len, buf, &olen);
  }
  if (rc == 0) {
    *out = buf;
    *out_len = olen;
    return 0;
  }
  mbedtls_platform_zeroize(buf, cap);
  free(buf);
  return rc;
}
