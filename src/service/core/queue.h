/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#ifndef QV_QUEUE_H
#define QV_QUEUE_H

#include "qspeech.h"

enum qv_lane { QV_SAY = 0, QV_ALERT = 1 };
#define QV_SAY_CAP 32u     /* Waiting normal sentences, excludes active. */
#define QV_ALERT_CAP 8u    /* Waiting alerts, separate reserved storage. */
struct qv_request {
    qs_id id;                       /* Set by queue on acceptance. */
    enum qv_lane lane;              /* FIFO within each lane. */
    char text[QS_TEXT_MAX + 1];     /* NUL terminated valid UTF8. */
    char voice[QS_VOICE_MAX + 1];   /* NUL terminated voice at admission. */
    unsigned rate;                  /* Percent, 50 through 200. */
    unsigned volume;                /* Percent, 0 through 100. */
};
struct qv_queue {
    struct qv_request say[QV_SAY_CAP], alert[QV_ALERT_CAP]; /* Owned copies. */
    unsigned head[2], count[2]; /* Oldest slot and occupancy, indexed by qv_lane. */
    qs_id next_id;              /* Starts at 1. Zero marks exhausted IDs. */
};
/* Single service owner serializes all queue operations. No allocation. */
void qv_queue_init(struct qv_queue *q);
/* Validate, copy and assign next ID. FULL on full lane or exhausted IDs.
 * On rejection preserve the queue, next ID and output. */
int qv_queue_push(struct qv_queue *q, const struct qv_request *req, qs_id *id_out);
/* Pop oldest from named lane into out. Empty lane returns QS_UNAVAILABLE.
 * Stop drains each lane this way so callers can emit one end event per id. */
int qv_queue_pop(struct qv_queue *q, enum qv_lane lane, struct qv_request *out);

#endif
