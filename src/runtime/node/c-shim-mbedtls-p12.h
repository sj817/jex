#ifndef JEX_C_SHIM_MBEDTLS_P12_H
#define JEX_C_SHIM_MBEDTLS_P12_H

// ---- PKCS#12 KDF, MAC Verification, PBES2 & PKCS#12-PBE Decryption ----
// Return codes: 0=ok, -1=internal/oom, -2=unsupported alg,
// -3=bad format, -4=bad decrypt, -5=mac fail.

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

#endif
