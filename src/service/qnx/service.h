/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#ifndef QV_SERVICE_H
#define QV_SERVICE_H

#include <pthread.h>
#include <stdbool.h>
#include "output.h"
#include "queue.h"

struct qv_service {
    pthread_mutex_t lock;
    pthread_cond_t work;
    struct qv_output output;
    struct qv_queue queue;
    struct qv_request settings;
    struct qv_request active;
    bool log_only;
    bool engine_up;
    bool busy;
    bool started;
    enum qs_end_reason end_at_boundary;
};

extern struct qv_service speech;

int qv_service_start(void);
/* Verify a replacement before taking the service lock to swap it in. */
int qv_reload_alerts(const char *path);
/* Call with speech.lock held. Ending active speech and playing a block both
 * release it during output and take it again before returning. The playback
 * worker owns output. */
bool qv_idle_locked(void);
int qv_admit_locked(const char *line, enum qv_lane lane, qs_id *id);
void qv_stop_locked(void);
void qv_emit_locked(enum qs_event_kind kind, qs_id id, enum qs_end_reason reason);
void qv_end_active_locked(enum qs_end_reason reason);
void qv_play_block_locked(const struct qv_block *block, unsigned rate);

#endif
