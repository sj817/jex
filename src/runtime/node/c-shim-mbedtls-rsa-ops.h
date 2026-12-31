#ifndef JEX_C_SHIM_MBEDTLS_RSA_OPS_H
#define JEX_C_SHIM_MBEDTLS_RSA_OPS_H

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
  if (rc != 0 || mbedtls_pk_get_type(&pk) != MBEDTLS_PK_RSA) {
    mbedtls_pk_free(&pk);
    return -3;
  }
  mbedtls_rsa_context *rsa = mbedtls_pk_rsa(pk);
  size_t klen = mbedtls_rsa_get_len(rsa);
  uint8_t *sig = (uint8_t *)malloc(klen);
  if (!sig) {
    mbedtls_pk_free(&pk);
    return -4;
  }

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
  if (rc != 0) {
    free(sig);
    return rc;
  }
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
  if (rc != 0 || mbedtls_pk_get_type(&pk) != MBEDTLS_PK_RSA) {
    mbedtls_pk_free(&pk);
    return -3;
  }
  mbedtls_rsa_context *rsa = mbedtls_pk_rsa(pk);
  if (sig_len != mbedtls_rsa_get_len(rsa)) {
    mbedtls_pk_free(&pk);
    return 0;
  }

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
  if (rc != 0 || mbedtls_pk_get_type(&pk) != MBEDTLS_PK_RSA) {
    mbedtls_pk_free(&pk);
    return -3;
  }
  mbedtls_rsa_context *rsa = mbedtls_pk_rsa(pk);
  size_t klen = mbedtls_rsa_get_len(rsa);
  uint8_t *buf = (uint8_t *)malloc(klen);
  if (!buf) {
    mbedtls_pk_free(&pk);
    return -4;
  }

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
  if (rc != 0) {
    free(buf);
    return rc;
  }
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
  if (rc != 0 || mbedtls_pk_get_type(&pk) != MBEDTLS_PK_RSA) {
    mbedtls_pk_free(&pk);
    return -3;
  }
  mbedtls_rsa_context *rsa = mbedtls_pk_rsa(pk);
  size_t klen = mbedtls_rsa_get_len(rsa);
  if (in_len != klen) {
    mbedtls_pk_free(&pk);
    return -5;
  }

  uint8_t *buf = (uint8_t *)malloc(klen);
  if (!buf) {
    mbedtls_pk_free(&pk);
    return -4;
  }
  size_t olen = 0;
  if (padding == 1) {
    mbedtls_rsa_set_padding(rsa, MBEDTLS_RSA_PKCS_V15, MBEDTLS_MD_NONE);
    rc = mbedtls_rsa_rsaes_pkcs1_v15_decrypt(rsa, jex_rng_cb, NULL, &olen, in, buf, klen);
  } else {
    mbedtls_md_type_t md = map_md(oaep_md_id);
    if (md == MBEDTLS_MD_NONE) md = MBEDTLS_MD_SHA1;
    mbedtls_rsa_set_padding(rsa, MBEDTLS_RSA_PKCS_V21, md);
    rc = mbedtls_rsa_rsaes_oaep_decrypt(rsa, jex_rng_cb, NULL, label, label_len,
                                        &olen, in, buf, klen);
  }
  mbedtls_pk_free(&pk);
  if (rc != 0) {
    free(buf);
    return rc;
  }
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
  if (rc != 0 || mbedtls_pk_get_type(&pk) != MBEDTLS_PK_RSA) {
    mbedtls_pk_free(&pk);
    return -3;
  }
  mbedtls_rsa_context *rsa = mbedtls_pk_rsa(pk);
  size_t klen = mbedtls_rsa_get_len(rsa);
  if (in_len + 11 > klen) {
    mbedtls_pk_free(&pk);
    return -5;
  }

  uint8_t *em = (uint8_t *)malloc(klen);
  uint8_t *buf = (uint8_t *)malloc(klen);
  if (!em || !buf) {
    free(em);
    free(buf);
    mbedtls_pk_free(&pk);
    return -4;
  }
  em[0] = 0x00;
  em[1] = 0x01;
  size_t ps = klen - in_len - 3;
  memset(em + 2, 0xff, ps);
  em[2 + ps] = 0x00;
  memcpy(em + 3 + ps, in, in_len);
  rc = mbedtls_rsa_private(rsa, jex_rng_cb, NULL, em, buf);
  free(em);
  mbedtls_pk_free(&pk);
  if (rc != 0) {
    free(buf);
    return rc;
  }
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
  if (rc != 0 || mbedtls_pk_get_type(&pk) != MBEDTLS_PK_RSA) {
    mbedtls_pk_free(&pk);
    return -3;
  }
  mbedtls_rsa_context *rsa = mbedtls_pk_rsa(pk);
  size_t klen = mbedtls_rsa_get_len(rsa);
  if (in_len != klen) {
    mbedtls_pk_free(&pk);
    return -5;
  }

  uint8_t *em = (uint8_t *)malloc(klen);
  if (!em) {
    mbedtls_pk_free(&pk);
    return -4;
  }
  rc = mbedtls_rsa_public(rsa, in, em);
  mbedtls_pk_free(&pk);
  if (rc != 0 || em[0] != 0x00 || em[1] != 0x01) {
    free(em);
    return -6;
  }
  size_t i = 2;
  while (i < klen && em[i] == 0xff) i++;
  if (i < 10 || i >= klen || em[i] != 0x00) {
    free(em);
    return -6;
  }
  size_t plen = klen - i - 1;
  uint8_t *buf = (uint8_t *)malloc(plen > 0 ? plen : 1);

  if (!buf) {
    free(em);

    return -4;
  }

  if (plen > 0) memcpy(buf, em + i + 1, plen);
  free(em);
  *out = buf;
  *out_len = plen;

  return 0;
}


#endif
