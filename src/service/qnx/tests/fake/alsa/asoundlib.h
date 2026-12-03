/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#ifndef TEST_PCM_H
#define TEST_PCM_H

/* Test interface for the calls used by the speech output. */
typedef struct fake_pcm snd_pcm_t;
typedef long snd_pcm_sframes_t;
typedef unsigned long snd_pcm_uframes_t;
typedef enum {
    SND_PCM_STATE_SETUP, SND_PCM_STATE_PREPARED, SND_PCM_STATE_RUNNING, SND_PCM_STATE_XRUN
} snd_pcm_state_t;
typedef struct {
    snd_pcm_state_t state;
    snd_pcm_uframes_t played;
    snd_pcm_uframes_t available;
} snd_pcm_status_t;

enum { SND_PCM_STREAM_PLAYBACK, SND_PCM_NONBLOCK, SND_PCM_FORMAT_S32_LE,
       SND_PCM_FORMAT_S16_LE, SND_PCM_ACCESS_RW_INTERLEAVED };

#define snd_pcm_status_alloca(status) (*(status) = &(snd_pcm_status_t){0})

int snd_pcm_open(snd_pcm_t **pcm, const char *name, int stream, int flags);
int snd_pcm_close(snd_pcm_t *pcm);
int snd_pcm_drop(snd_pcm_t *pcm);
int snd_pcm_hw_free(snd_pcm_t *pcm);
int snd_pcm_nonblock(snd_pcm_t *pcm, int enabled);
int snd_pcm_set_params(snd_pcm_t *pcm, int format, int access, unsigned channels,
                       unsigned rate, int resample, unsigned latency);
int snd_pcm_get_params(snd_pcm_t *pcm, snd_pcm_uframes_t *buffer, snd_pcm_uframes_t *period);
snd_pcm_state_t snd_pcm_state(snd_pcm_t *pcm);
const char *snd_pcm_state_name(snd_pcm_state_t state);
int snd_pcm_prepare(snd_pcm_t *pcm);
snd_pcm_sframes_t snd_pcm_avail_update(snd_pcm_t *pcm);
snd_pcm_sframes_t snd_pcm_writei(snd_pcm_t *pcm, const void *samples, snd_pcm_uframes_t frames);
int snd_pcm_status(snd_pcm_t *pcm, snd_pcm_status_t *status);
snd_pcm_state_t snd_pcm_status_get_state(const snd_pcm_status_t *status);
snd_pcm_uframes_t snd_pcm_status_get_frame_count(const snd_pcm_t *pcm,
                                               const snd_pcm_status_t *status);
snd_pcm_uframes_t snd_pcm_status_get_avail(const snd_pcm_status_t *status);
snd_pcm_sframes_t snd_pcm_status_get_delay(const snd_pcm_status_t *status);
int snd_pcm_delay(snd_pcm_t *pcm, snd_pcm_sframes_t *delay);
const char *snd_strerror(int status);

#endif
