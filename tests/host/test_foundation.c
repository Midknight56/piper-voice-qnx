/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include <stdio.h>
#include "qspeech.h"
#include "qvoice_msgs.h"
#include "queue.h"
#include "lanes.h"
#include "cache.h"
#include "fade.h"

static int ring_layout(void)
{
    struct qv_ring ring;
    return sizeof ring.slot[0].samples == 2 * QV_BLOCK_SAMPLES &&
           sizeof ring.slot / sizeof ring.slot[0] == QV_RING_SLOTS &&
           QV_BLOCK_SAMPLES == 256 && QV_RING_SLOTS == 8 &&
           QV_DEFAULT_RATE == 22050 && QS_TEXT_MAX == 512;
}

int main(void)
{
    int ok = ring_layout();
    puts(ok ? "PASS ring layout" : "FAIL ring layout");
    return ok ? 0 : 1;
}
