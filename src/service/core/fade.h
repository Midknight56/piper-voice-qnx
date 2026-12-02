/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#ifndef QV_FADE_H
#define QV_FADE_H

#include <stddef.h>
#include <stdint.h>
#define QV_FADE_SAMPLES 64u /* Maximum old samples at the start of a cut block. */
/* Overwrite n signed mono samples in place. For n >= 2 multiply sample i by
 * (n-1-i)/(n-1), truncating toward zero after wide integer multiplication.
 * n == 1 sets silence. n == 0 does nothing. n <= one output block. */
void qv_fade_out(int16_t *samples, size_t n);

#endif
