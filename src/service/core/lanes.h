/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#ifndef QV_LANES_H
#define QV_LANES_H

#include "queue.h"

enum qv_action {
    QV_IDLE = 0, QV_CONTINUE = 1, QV_START_SAY = 2,
    QV_START_ALERT = 3, QV_CUT_TO_ALERT = 4
};
/* Call once before committing each output block. active is NULL when idle.
 * If idle choose alert first, then say. An active alert always continues.
 * An alert waiting during normal output ends the old id with QS_CUT.
 * Discard later engine blocks for that id. Keep no resume cursor.
 * This decision does not mutate the queue. */
enum qv_action qv_lane_next(const struct qv_queue *q, const struct qv_request *active);

#endif
