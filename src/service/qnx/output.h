/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#ifndef QV_OUTPUT_H
#define QV_OUTPUT_H

#include <alsa/asoundlib.h>
#include <stdbool.h>
#include "fade.h"
#include "qvoice_msgs.h"

struct qv_pcm_trace;
struct qv_pcm_history;

struct qv_output {
    int file;
    unsigned file_rate;
    uint32_t file_bytes;
    const char *device;
    snd_pcm_t *pcm;
    unsigned pcm_rate;
    size_t pcm_buffer;
    size_t pcm_period;
    size_t pcm_pending;
    size_t pcm_frame_bytes;
    uint8_t *pcm_samples;
    struct qv_pcm_history *pcm_history;
    struct qv_pcm_trace *pcm_trace;
    bool pcm_trace_checked;
    int16_t tail[QV_FADE_SAMPLES];
    size_t tail_count;
};

int qv_output_open(struct qv_output *output, const char *path, unsigned rate);
void qv_output_close(struct qv_output *output);
/* Submit one device period per write. Incomplete periods stay here until
 * more samples arrive or the request ends. Hold no service lock. */
int qv_output_write(struct qv_output *output, const struct qv_block *block,
                    unsigned rate, unsigned volume, bool fade, bool alert);
int qv_output_finish(struct qv_output *output, enum qs_end_reason reason, bool keep_stream,
                     bool alert);

#endif
