/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#ifndef QVOICE_ENGINE_FIXTURE_H
#define QVOICE_ENGINE_FIXTURE_H

#include "qvoice_msgs.h"

#define SHORT_SAMPLES (QV_BLOCK_SAMPLES + 17u)
#define LONG_SAMPLES ((QV_RING_SLOTS + 2u) * QV_BLOCK_SAMPLES + 53u)

static inline int16_t fixture_sample(unsigned index)
{
    return (int16_t)(101 - (int)(index % 203u));
}

#endif
