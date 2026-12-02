/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#ifndef QV_ALERT_H
#define QV_ALERT_H

#include <stddef.h>
#include <stdint.h>

struct qv_alert_bank;

struct qv_alert_clip {
    struct qv_alert_bank *bank;
    const int16_t *samples;
    size_t count;
};

int qv_alert_load(const char *path, unsigned rate, struct qv_alert_bank **result);
/* Find borrows the clip. Keep it before releasing any other reference to its bank. */
const struct qv_alert_clip *qv_alert_find(struct qv_alert_bank *bank, const char *text);
void qv_alert_keep(const struct qv_alert_clip *clip);
void qv_alert_put(struct qv_alert_bank *bank);

#endif
