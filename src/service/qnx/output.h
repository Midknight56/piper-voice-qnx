/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#ifndef QV_OUTPUT_H
#define QV_OUTPUT_H

#include <alsa/asoundlib.h>
#include "qvoice_msgs.h"

struct qv_output {
    int file;
    unsigned file_rate;
    uint32_t file_bytes;
    const char *device;
    snd_pcm_t *pcm;
    unsigned pcm_rate;
};

int qv_output_open(struct qv_output *output, const char *path, unsigned rate);
void qv_output_close(struct qv_output *output);
/* Return only after this block drains. The caller holds no service lock. */
int qv_output_write(struct qv_output *output, const struct qv_block *block,
                    unsigned rate, unsigned volume);

#endif
