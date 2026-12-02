/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include <stddef.h>

#include "lanes.h"

enum qv_action qv_lane_next(const struct qv_queue *queue, const struct qv_request *active)
{
    if (active != NULL) {
        return active->lane == QV_SAY && queue->count[QV_ALERT] ?
               QV_CUT_TO_ALERT : QV_CONTINUE;
    }
    if (queue->count[QV_ALERT]) {
        return QV_START_ALERT;
    }
    return queue->count[QV_SAY] ? QV_START_SAY : QV_IDLE;
}
