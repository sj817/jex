#ifndef JEX_C_SHIM_MBEDTLS_TLS_H
#define JEX_C_SHIM_MBEDTLS_TLS_H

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
    if (*p == '.') {
      p++;
      if (!*p) return 0;
    }
    else if (*p != '\0') return 0;
  }
  if (idx != 4 || *p != '\0') return 0;
  for (int i = 0; i < 4; i++) out[i] = (uint8_t)parts[i];
  return 4;
}

static int hex_val(char c) {
  if (c >= 48 && c <= 57) return c - 48;
  if (c >= 97 && c <= 102) return 10 + (c - 97);
  if (c >= 65 && c <= 70) return 10 + (c - 65);
  return -1;
}

static size_t parse_ipv6_lit(const char *s, uint8_t out[16]) {
  if (!s || !*s) return 0;
  char buf[128];
  size_t len = strlen(s);
  if (s[0] == 91 && len >= 2 && s[len - 1] == 93) {
    s++;
    len -= 2;
  }
  if (len == 0 || len >= sizeof(buf)) return 0;
  memcpy(buf, s, len);
  buf[len] = 0;
  uint16_t words[8];
  memset(words, 0, sizeof(words));
  int count = 0;
  int comp = -1;
  const char *p = buf;
  if (*p == 58) {
    if (p[1] != 58) return 0;
    comp = 0;
    p += 2;
  }
  while (*p) {
    if (count >= 8) return 0;
    if (strchr(p, 46)) {
      uint8_t v4[4];
      if (count > 6 || parse_ipv4_lit(p, v4) != 4) return 0;
      words[count++] = (uint16_t)(((unsigned)v4[0] << 8) | v4[1]);
      words[count++] = (uint16_t)(((unsigned)v4[2] << 8) | v4[3]);
      p += strlen(p);
      break;
    }
    unsigned int val = 0;
    int digits = 0;
    while (*p && *p != 58) {
      int hv = hex_val(*p);
      if (hv < 0 || digits >= 4) return 0;
      val = (val << 4) | (unsigned int)hv;
      digits++;
      p++;
    }
    if (digits == 0) return 0;
    words[count++] = (uint16_t)val;
    if (*p == 58) {
      p++;
      if (*p == 58) {
        if (comp >= 0) return 0;
        comp = count;
        p++;
      } else if (!*p) {
        return 0;
      }
    }
  }
  if (comp >= 0) {
    int shift = 8 - count;
    if (shift <= 0) return 0;
    for (int i = count - 1; i >= comp; i--) words[i + shift] = words[i];
    for (int i = comp; i < comp + shift; i++) words[i] = 0;
  } else if (count != 8) {
    return 0;
  }
  for (int i = 0; i < 8; i++) {
    out[i * 2] = (uint8_t)(words[i] >> 8);
    out[i * 2 + 1] = (uint8_t)(words[i] & 0xff);
  }
  return 16;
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
  if (!cbuf || !kbuf) {
    free(cbuf);
    free(kbuf);
    goto fail;
  }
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
  if (verify_peer) {
    if (ca_pem && ca_len > 0) {
      uint8_t *cbuf = (uint8_t *)malloc(ca_len + 1);
      if (!cbuf) goto fail;
      memcpy(cbuf, ca_pem, ca_len);
      cbuf[ca_len] = 0;
      rc = mbedtls_x509_crt_parse(&c->cert, cbuf, ca_len + 1);
      free(cbuf);
      if (rc != 0) goto fail;
      mbedtls_ssl_conf_ca_chain(&c->conf, &c->cert, NULL);
    }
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
    if (conn->ip_len == 0) conn->ip_len = parse_ipv6_lit(sni_host, conn->ip_bytes);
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


#endif
