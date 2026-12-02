/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#ifndef QV_CACHE_H
#define QV_CACHE_H

#include "qspeech.h"

#define QV_CACHE_CAP 32u /* Max configured alert sentences for one voice. */
#define QV_PATH_MAX 255u /* Bytes before NUL in the stored file path. */
struct qv_cache_entry {
    char text[QS_TEXT_MAX + 1]; /* Exact UTF8 sentence, no trailing LF. */
    char path[QV_PATH_MAX + 1]; /* Owned, NUL terminated file name. */
    uint8_t sha256[32]; /* SHA256 of complete WAV bytes including header. */
};
struct qv_cache {
    unsigned count; /* Zero initialize. Number of verified entries. */
    struct qv_cache_entry entry[QV_CACHE_CAP]; /* Read only during playback. */
};
/* Loader verifies hash, rate and WAV format before insertion. One immutable
 * bank per configured alert voice and rate. Volume is applied at playback.
 * Duplicate text or invalid entry returns QS_INVALID. Capacity returns FULL. */
int qv_cache_add(struct qv_cache *bank, const struct qv_cache_entry *entry);
/* Case sensitive byte match. Returns borrowed entry or NULL for a miss. */
const struct qv_cache_entry *qv_cache_find(const struct qv_cache *bank, const char *text);

#endif
