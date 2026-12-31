#ifndef JEX_C_SHIM_MBEDTLS_RSA_H
#define JEX_C_SHIM_MBEDTLS_RSA_H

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
    if (rc != 0) {
      free(*pkcs8_out);
      *pkcs8_out = NULL;
    }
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
  if (!buf) {
    mbedtls_pk_free(&pk);
    return -1;
  }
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
  if (!buf) {
    mbedtls_pk_free(&pk);
    return -1;
  }
  memcpy(buf, in, in_len);
  buf[in_len] = '\0';
  size_t parse_len = is_pem ? in_len + 1 : in_len;
  int rc = mbedtls_pk_parse_key(&pk, buf, parse_len, NULL, 0, jex_rng_cb, NULL);
  free(buf);
  if (rc == 0 && mbedtls_pk_get_type(&pk) != MBEDTLS_PK_RSA) rc = -2;
  if (rc == 0) rc = export_pk_der(&pk, 1, 0, pkcs8_out, pkcs8_len);
  if (rc == 0 && spki_out) {
    rc = export_pk_der(&pk, 0, 0, spki_out, spki_len);
    if (rc != 0) {
      free(*pkcs8_out);
      *pkcs8_out = NULL;
    }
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
  if (rc != 0) {
    mbedtls_pk_free(&pk);
    return rc;
  }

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
                        ? (is_pkcs1 ? "-----BEGIN RSA PRIVATE KEY-----\n"
                           : "-----BEGIN PRIVATE KEY-----\n")
                       
                    : (is_pkcs1 ? "-----BEGIN RSA PUBLIC KEY-----\n" : "-----BEGIN PUBLIC KEY-----\n");
  const char *ftr = is_priv
                        ? (is_pkcs1 ? "-----END RSA PRIVATE KEY-----\n"
                           : "-----END PRIVATE KEY-----\n")
                       
                    : (is_pkcs1 ? "-----END RSA PUBLIC KEY-----\n" : "-----END PUBLIC KEY-----\n");
  rc = encode_pem(hdr, ftr, raw, raw_len, out, out_len);
  free(raw);
  return rc;
}


#endif
