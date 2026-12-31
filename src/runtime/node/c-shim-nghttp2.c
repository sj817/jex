// Thin ABI-safe C shim over nghttp2 1.65.0 for Jex node:http2.
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define NGHTTP2_STATICLIB 1
#include "nghttp2/nghttp2.h"

typedef struct {
  const uint8_t *name;
  size_t name_len;
  const uint8_t *value;
  size_t value_len;
} JexH2Header;

typedef void (*jex_h2_on_header_fn)(void *user, int32_t stream_id,
                                    const uint8_t *name, size_t name_len,
                                    const uint8_t *val, size_t val_len);
typedef void (*jex_h2_on_headers_done_fn)(void *user, int32_t stream_id, int end_stream);
typedef void (*jex_h2_on_data_fn)(void *user, int32_t stream_id,
                                  const uint8_t *data, size_t len);
typedef void (*jex_h2_on_end_stream_fn)(void *user, int32_t stream_id);
typedef void (*jex_h2_on_close_fn)(void *user, int32_t stream_id, uint32_t err_code);
typedef void (*jex_h2_on_goaway_fn)(void *user, int32_t last_stream_id, uint32_t err_code);
typedef void (*jex_h2_on_push_promise_fn)(void *user, int32_t stream_id,
                                          int32_t promised_stream_id);
typedef void (*jex_h2_on_settings_fn)(void *user, int remote_push_enabled);

typedef struct {
  jex_h2_on_header_fn on_header;
  jex_h2_on_headers_done_fn on_headers_done;
  jex_h2_on_data_fn on_data;
  jex_h2_on_end_stream_fn on_end_stream;
  jex_h2_on_close_fn on_close;
  jex_h2_on_goaway_fn on_goaway;
  jex_h2_on_push_promise_fn on_push_promise;
  jex_h2_on_settings_fn on_settings;
} JexH2Callbacks;

typedef struct JexH2OutBuf {
  int32_t stream_id;
  uint8_t *data;
  size_t len;
  size_t cap;
  size_t pos;
  int eof;
  struct JexH2OutBuf *next;
} JexH2OutBuf;

typedef struct {
  nghttp2_session *sess;
  JexH2Callbacks cbs;
  void *user;
  JexH2OutBuf *out_head;
} JexH2Session;

void jex_h2_free(void *p) { free(p); }

static JexH2OutBuf *find_out_buf(JexH2Session *s, int32_t stream_id) {
  for (JexH2OutBuf *b = s->out_head; b; b = b->next) {
    if (b->stream_id == stream_id) return b;
  }
  return NULL;
}

static void remove_out_buf(JexH2Session *s, int32_t stream_id) {
  JexH2OutBuf **pp = &s->out_head;
  while (*pp) {
    if ((*pp)->stream_id == stream_id) {
      JexH2OutBuf *cur = *pp;
      *pp = cur->next;
      free(cur->data);
      free(cur);
      return;
    }
    pp = &(*pp)->next;
  }
}

static JexH2OutBuf *alloc_out_buf(JexH2Session *s, int32_t stream_id) {
  JexH2OutBuf *b = (JexH2OutBuf *)calloc(1, sizeof(JexH2OutBuf));
  if (!b) return NULL;
  b->stream_id = stream_id;
  b->next = s->out_head;
  s->out_head = b;
  return b;
}

static int append_out_buf(JexH2OutBuf *b, const uint8_t *data, size_t len) {
  if (len == 0) return 0;
  if (b->pos > 0 && b->pos == b->len) {
    b->pos = 0;
    b->len = 0;
  }
  if (len > SIZE_MAX - b->len) return -1;
  size_t need = b->len + len;
  if (need > b->cap) {
    size_t ncap = b->cap ? (b->cap > SIZE_MAX / 2 ? need : b->cap * 2) : 1024;
    while (ncap < need) ncap = ncap > SIZE_MAX / 2 ? need : ncap * 2;
    uint8_t *nb = (uint8_t *)realloc(b->data, ncap);
    if (!nb) return -1;
    b->data = nb;
    b->cap = ncap;
  }
  memcpy(b->data + b->len, data, len);
  b->len += len;
  return 0;
}

static nghttp2_ssize data_read_cb(nghttp2_session *session, int32_t stream_id,
                                  uint8_t *buf, size_t length, uint32_t *data_flags,
                                  nghttp2_data_source *source, void *user_data) {
  (void)session;
  (void)stream_id;
  (void)user_data;
  JexH2OutBuf *b = (JexH2OutBuf *)source->ptr;
  if (!b) {
    *data_flags |= NGHTTP2_DATA_FLAG_EOF;
    return 0;
  }
  size_t avail = b->len - b->pos;
  if (avail == 0) {
    if (b->eof) {
      *data_flags |= NGHTTP2_DATA_FLAG_EOF;
      return 0;
    }
    return NGHTTP2_ERR_DEFERRED;
  }
  size_t take = avail < length ? avail : length;
  memcpy(buf, b->data + b->pos, take);
  b->pos += take;
  if (b->pos == b->len && b->eof) {
    *data_flags |= NGHTTP2_DATA_FLAG_EOF;
  }
  return (nghttp2_ssize)take;
}

int jex_h2_remote_push_enabled(void *ptr) {
  JexH2Session *s = (JexH2Session *)ptr;
  return nghttp2_session_get_remote_settings(s->sess, NGHTTP2_SETTINGS_ENABLE_PUSH) != 0 ? 1 : 0;
}

static int on_header_cb(nghttp2_session *session, const nghttp2_frame *frame,
                        const uint8_t *name, size_t namelen,
                        const uint8_t *value, size_t valuelen,
                        uint8_t flags, void *user_data) {
  (void)session;
  (void)flags;
  JexH2Session *s = (JexH2Session *)user_data;
  if (!s->cbs.on_header) return 0;
  if (frame->hd.type == NGHTTP2_HEADERS) {
    s->cbs.on_header(s->user, frame->hd.stream_id, name, namelen, value, valuelen);
  } else if (frame->hd.type == NGHTTP2_PUSH_PROMISE) {
    s->cbs.on_header(s->user, frame->push_promise.promised_stream_id, name, namelen, value, valuelen);
  }
  return 0;
}

static int on_frame_recv_cb(nghttp2_session *session, const nghttp2_frame *frame,
                            void *user_data) {
  (void)session;
  JexH2Session *s = (JexH2Session *)user_data;
  int end_stream = (frame->hd.flags & NGHTTP2_FLAG_END_STREAM) != 0;
  if (frame->hd.type == NGHTTP2_HEADERS) {
    if (s->cbs.on_headers_done) s->cbs.on_headers_done(s->user, frame->hd.stream_id, end_stream);
    if (end_stream && s->cbs.on_end_stream) s->cbs.on_end_stream(s->user, frame->hd.stream_id);
  } else if (frame->hd.type == NGHTTP2_DATA) {
    if (end_stream && s->cbs.on_end_stream) s->cbs.on_end_stream(s->user, frame->hd.stream_id);
  } else if (frame->hd.type == NGHTTP2_PUSH_PROMISE) {
    if (s->cbs.on_push_promise) {
      s->cbs.on_push_promise(s->user, frame->hd.stream_id, frame->push_promise.promised_stream_id);
    }
  } else if (frame->hd.type == NGHTTP2_SETTINGS) {
    if ((frame->hd.flags & NGHTTP2_FLAG_ACK) == 0 && s->cbs.on_settings) {
      s->cbs.on_settings(s->user, jex_h2_remote_push_enabled(s));
    }
  } else if (frame->hd.type == NGHTTP2_GOAWAY) {
    if (s->cbs.on_goaway) {
      s->cbs.on_goaway(s->user, frame->goaway.last_stream_id, frame->goaway.error_code);
    }
  }
  return 0;
}

static int on_data_chunk_cb(nghttp2_session *session, uint8_t flags,
                            int32_t stream_id, const uint8_t *data, size_t len,
                            void *user_data) {
  (void)session;
  (void)flags;
  JexH2Session *s = (JexH2Session *)user_data;
  if (s->cbs.on_data && len > 0) s->cbs.on_data(s->user, stream_id, data, len);
  return 0;
}

static int on_stream_close_cb(nghttp2_session *session, int32_t stream_id,
                              uint32_t error_code, void *user_data) {
  (void)session;
  JexH2Session *s = (JexH2Session *)user_data;
  remove_out_buf(s, stream_id);
  if (s->cbs.on_close) s->cbs.on_close(s->user, stream_id, error_code);
  return 0;
}

void *jex_h2_session_new(int is_server, int enable_push, const JexH2Callbacks *cbs, void *user_data) {
  JexH2Session *s = (JexH2Session *)calloc(1, sizeof(JexH2Session));
  if (!s) return NULL;
  s->cbs = *cbs;
  s->user = user_data;
  nghttp2_session_callbacks *ng_cbs = NULL;
  if (nghttp2_session_callbacks_new(&ng_cbs) != 0) {
    free(s);
    return NULL;
  }
  nghttp2_session_callbacks_set_on_header_callback(ng_cbs, on_header_cb);
  nghttp2_session_callbacks_set_on_frame_recv_callback(ng_cbs, on_frame_recv_cb);
  nghttp2_session_callbacks_set_on_data_chunk_recv_callback(ng_cbs, on_data_chunk_cb);
  nghttp2_session_callbacks_set_on_stream_close_callback(ng_cbs, on_stream_close_cb);
  int rc = is_server
               ? nghttp2_session_server_new(&s->sess, ng_cbs, s)
               : nghttp2_session_client_new(&s->sess, ng_cbs, s);
  nghttp2_session_callbacks_del(ng_cbs);
  if (rc != 0) {
    free(s);
    return NULL;
  }
  nghttp2_settings_entry iv[2];
  size_t niv = 1;
  iv[0].settings_id = NGHTTP2_SETTINGS_MAX_CONCURRENT_STREAMS;
  iv[0].value = 100;
  if (!is_server) {
    iv[1].settings_id = NGHTTP2_SETTINGS_ENABLE_PUSH;
    iv[1].value = enable_push ? 1 : 0;
    niv = 2;
  }
  nghttp2_submit_settings(s->sess, NGHTTP2_FLAG_NONE, iv, niv);
  return s;
}

void jex_h2_session_free(void *ptr) {
  if (!ptr) return;
  JexH2Session *s = (JexH2Session *)ptr;
  if (s->sess) nghttp2_session_del(s->sess);
  while (s->out_head) {
    JexH2OutBuf *cur = s->out_head;
    s->out_head = cur->next;
    free(cur->data);
    free(cur);
  }
  free(s);
}

int64_t jex_h2_session_recv(void *ptr, const uint8_t *data, size_t len) {
  JexH2Session *s = (JexH2Session *)ptr;
  return (int64_t)nghttp2_session_mem_recv2(s->sess, data, len);
}

int jex_h2_session_take_out(void *ptr, uint8_t **out_ptr, size_t *out_len) {
  JexH2Session *s = (JexH2Session *)ptr;
  size_t cap = 0, total = 0;
  uint8_t *buf = NULL;
  while (1) {
    const uint8_t *chunk = NULL;
    nghttp2_ssize n = nghttp2_session_mem_send2(s->sess, &chunk);
    if (n < 0) {
      free(buf);
      return (int)n;
    }
    if (n == 0) break;
    if ((size_t)n > SIZE_MAX - total) {
      free(buf);
      return NGHTTP2_ERR_NOMEM;
    }
    size_t need = total + (size_t)n;
    if (need > cap) {
      size_t ncap = cap ? (cap > SIZE_MAX / 2 ? need : cap * 2) : 4096;
      while (ncap < need) ncap = ncap > SIZE_MAX / 2 ? need : ncap * 2;
      uint8_t *nb = (uint8_t *)realloc(buf, ncap);
      if (!nb) {
        free(buf);
        return -1;
      }
      buf = nb;
      cap = ncap;
    }
    memcpy(buf + total, chunk, (size_t)n);
    total += (size_t)n;
  }
  *out_ptr = buf;
  *out_len = total;
  return 0;
}

int32_t jex_h2_submit_request(void *ptr, const JexH2Header *hdrs, size_t nhdrs,
                              int end_stream) {
  JexH2Session *s = (JexH2Session *)ptr;
  nghttp2_nv *nva = (nghttp2_nv *)malloc(sizeof(nghttp2_nv) * (nhdrs ? nhdrs : 1));
  if (!nva) return -1;
  for (size_t i = 0; i < nhdrs; i++) {
    nva[i].name = (uint8_t *)hdrs[i].name;
    nva[i].namelen = hdrs[i].name_len;
    nva[i].value = (uint8_t *)hdrs[i].value;
    nva[i].valuelen = hdrs[i].value_len;
    nva[i].flags = NGHTTP2_NV_FLAG_NONE;
  }
  nghttp2_data_provider2 dp;
  JexH2OutBuf *ob = NULL;
  if (!end_stream) {
    ob = alloc_out_buf(s, 0);
    if (!ob) {
      free(nva);
      return -1;
    }
    dp.source.ptr = ob;
    dp.read_callback = data_read_cb;
  }
  int32_t sid = nghttp2_submit_request2(s->sess, NULL, nva, nhdrs,
                                        end_stream ? NULL : &dp, NULL);
  free(nva);
  if (ob) {
    if (sid < 0) { remove_out_buf(s, 0); }
    else { ob->stream_id = sid; }
  }
  return sid;
}

int jex_h2_submit_response(void *ptr, int32_t stream_id,
                           const JexH2Header *hdrs, size_t nhdrs, int end_stream) {
  JexH2Session *s = (JexH2Session *)ptr;
  nghttp2_nv *nva = (nghttp2_nv *)malloc(sizeof(nghttp2_nv) * (nhdrs ? nhdrs : 1));
  if (!nva) return -1;
  for (size_t i = 0; i < nhdrs; i++) {
    nva[i].name = (uint8_t *)hdrs[i].name;
    nva[i].namelen = hdrs[i].name_len;
    nva[i].value = (uint8_t *)hdrs[i].value;
    nva[i].valuelen = hdrs[i].value_len;
    nva[i].flags = NGHTTP2_NV_FLAG_NONE;
  }
  nghttp2_data_provider2 dp;
  JexH2OutBuf *ob = NULL;
  if (!end_stream) {
    ob = alloc_out_buf(s, stream_id);
    if (!ob) {
      free(nva);
      return -1;
    }
    dp.source.ptr = ob;
    dp.read_callback = data_read_cb;
  }
  int rc = nghttp2_submit_response2(s->sess, stream_id, nva, nhdrs,
                                    end_stream ? NULL : &dp);
  free(nva);
  if (rc != 0 && ob) remove_out_buf(s, stream_id);
  return rc;
}

int32_t jex_h2_submit_push_promise(void *ptr, int32_t stream_id,
                                   const JexH2Header *hdrs, size_t nhdrs) {
  JexH2Session *s = (JexH2Session *)ptr;
  if (nghttp2_session_get_remote_settings(s->sess, NGHTTP2_SETTINGS_ENABLE_PUSH) == 0) {
    return NGHTTP2_ERR_PUSH_DISABLED;
  }
  nghttp2_nv *nva = (nghttp2_nv *)malloc(sizeof(nghttp2_nv) * (nhdrs ? nhdrs : 1));
  if (!nva) return NGHTTP2_ERR_NOMEM;
  for (size_t i = 0; i < nhdrs; i++) {
    nva[i].name = (uint8_t *)hdrs[i].name;
    nva[i].namelen = hdrs[i].name_len;
    nva[i].value = (uint8_t *)hdrs[i].value;
    nva[i].valuelen = hdrs[i].value_len;
    nva[i].flags = NGHTTP2_NV_FLAG_NONE;
  }
  int32_t pid = nghttp2_submit_push_promise(s->sess, NGHTTP2_FLAG_NONE, stream_id,
                                            nva, nhdrs, NULL);
  free(nva);
  return pid;
}

int jex_h2_stream_write(void *ptr, int32_t stream_id,
                        const uint8_t *data, size_t len, int end_stream) {
  JexH2Session *s = (JexH2Session *)ptr;
  JexH2OutBuf *ob = find_out_buf(s, stream_id);
  if (!ob) return -1;
  if (len > 0 && append_out_buf(ob, data, len) != 0) return -2;
  if (end_stream) ob->eof = 1;
  int rc = nghttp2_session_resume_data(s->sess, stream_id);
  return rc == NGHTTP2_ERR_INVALID_ARGUMENT ? 0 : rc;
}

int jex_h2_submit_rst_stream(void *ptr, int32_t stream_id, uint32_t error_code) {
  JexH2Session *s = (JexH2Session *)ptr;
  return nghttp2_submit_rst_stream(s->sess, NGHTTP2_FLAG_NONE, stream_id, error_code);
}

int jex_h2_submit_goaway(void *ptr, uint32_t error_code) {
  JexH2Session *s = (JexH2Session *)ptr;
  int32_t last_id = nghttp2_session_get_last_proc_stream_id(s->sess);
  return nghttp2_submit_goaway(s->sess, NGHTTP2_FLAG_NONE, last_id, error_code, NULL, 0);
}

int jex_h2_session_want_io(void *ptr) {
  JexH2Session *s = (JexH2Session *)ptr;
  return nghttp2_session_want_read(s->sess) || nghttp2_session_want_write(s->sess);
}
