/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include "fade.h"

void qv_fade_out(int16_t *samples, size_t n)
{
    if (n < 2) {
        if (n == 1) {
            samples[0] = 0;
        }
        return;
    }

    int32_t last = (int32_t)(n - 1);
    for (int32_t i = 0; i <= last; ++i) {
        samples[i] = (int16_t)((int32_t)samples[i] * (last - i) / last);
    }
}
