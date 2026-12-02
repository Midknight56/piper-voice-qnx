/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "output.h"

static void put32(uint8_t *dest, uint32_t value)
{
    for (unsigned byte = 0; byte < 4; ++byte)
        dest[byte] = (uint8_t)(value >> (byte * 8));
}

static int write_at(int file, const void *data, size_t size, off_t offset)
{
    const uint8_t *next = data;
    while (size) {
        ssize_t count = pwrite(file, next, size, offset);
        if (count < 0 && errno == EINTR)
            continue;
        if (count <= 0)
            return -1;
        next += count;
        size -= (size_t)count;
        offset += count;
    }
    return 0;
}

static int wav_header(const struct qv_output *output, uint32_t bytes)
{
    uint8_t header[44] = {
        'R', 'I', 'F', 'F', 0, 0, 0, 0, 'W', 'A', 'V', 'E',
        'f', 'm', 't', ' ', 16, 0, 0, 0, 1, 0, 1, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 16, 0,
        'd', 'a', 't', 'a', 0, 0, 0, 0
    };
    put32(header + 4, 36 + bytes);
    put32(header + 24, output->file_rate);
    put32(header + 28, 2 * output->file_rate);
    put32(header + 40, bytes);
    return write_at(output->file, header, sizeof header, 0);
}

int qv_output_open(struct qv_output *output, const char *path, unsigned rate)
{
    output->file = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (output->file == -1)
        return -1;
    output->file_rate = rate;
    return wav_header(output, 0);
}

void qv_output_close(struct qv_output *output)
{
    if (output->pcm) {
        snd_pcm_close(output->pcm);
        output->pcm = NULL;
    }
    if (output->file != -1) {
        close(output->file);
        output->file = -1;
    }
}

static int write_wav(struct qv_output *output, const int16_t *samples, size_t count)
{
    uint32_t bytes = (uint32_t)(count * sizeof *samples);
    if (bytes > UINT32_MAX - 36 - output->file_bytes)
        return -1;
    uint32_t total = output->file_bytes + bytes;
    if (write_at(output->file, samples, bytes, 44 + (off_t)output->file_bytes) ||
        wav_header(output, total))
        return -1;
    output->file_bytes = total;
    return 0;
}

static int open_pcm(struct qv_output *output, unsigned rate)
{
    if (output->pcm && output->pcm_rate == rate)
        return 0;
    if (output->pcm) {
        snd_pcm_close(output->pcm);
        output->pcm = NULL;
    }
    snd_pcm_t *pcm;
    int status = snd_pcm_open(&pcm, output->device, SND_PCM_STREAM_PLAYBACK, SND_PCM_NONBLOCK);
    if (status < 0)
        return status;
    unsigned latency = 2 * QV_BLOCK_SAMPLES * 1000000u / rate;
    status = snd_pcm_set_params(pcm, SND_PCM_FORMAT_S16_LE,
                                SND_PCM_ACCESS_RW_INTERLEAVED, 1, rate, 1, latency);
    if (status < 0) {
        snd_pcm_close(pcm);
        return status;
    }
    output->pcm = pcm;
    output->pcm_rate = rate;
    return 0;
}

static int drain_block(snd_pcm_t *pcm)
{
    if (snd_pcm_state(pcm) == SND_PCM_STATE_PREPARED) {
        int status = snd_pcm_start(pcm);
        if (status < 0 && status != -EPIPE)
            return status;
    }
    const struct timespec pause = {.tv_nsec = 1000000};
    for (unsigned attempt = 0; attempt < 200; ++attempt) {
        snd_pcm_sframes_t pending;
        int status = snd_pcm_delay(pcm, &pending);
        if (status == -EPIPE || (status == 0 && pending <= 0))
            return 0;
        if (status < 0)
            return status;
        nanosleep(&pause, NULL);
    }
    return -ETIMEDOUT;
}

static int write_pcm(struct qv_output *output, const int16_t *samples, size_t count,
                     unsigned rate)
{
    int status = open_pcm(output, rate);
    if (status < 0)
        return status;
    snd_pcm_t *pcm = output->pcm;
    if (snd_pcm_state(pcm) == SND_PCM_STATE_XRUN && (status = snd_pcm_prepare(pcm)) < 0)
        return status;
    size_t sent = 0;
    for (unsigned attempt = 0; sent < count && attempt < 8; ++attempt) {
        snd_pcm_sframes_t wrote = snd_pcm_writei(pcm, samples + sent, count - sent);
        if (wrote > 0) {
            sent += (size_t)wrote;
        } else if (wrote == -EAGAIN || wrote == 0) {
            if ((status = snd_pcm_wait(pcm, 25)) <= 0)
                return status ? status : -ETIMEDOUT;
        } else {
            return (int)wrote;
        }
    }
    return sent == count ? drain_block(pcm) : -EIO;
}

int qv_output_write(struct qv_output *output, const struct qv_block *block,
                    unsigned rate, unsigned volume)
{
    int16_t samples[QV_BLOCK_SAMPLES];
    for (unsigned i = 0; i < block->count; ++i)
        samples[i] = (int16_t)((int32_t)block->samples[i] * (int)volume / 100);
    if (output->file != -1)
        return rate == output->file_rate ? write_wav(output, samples, block->count) : -1;
    int status = write_pcm(output, samples, block->count, rate);
    if (status < 0 && output->pcm) {
        snd_pcm_close(output->pcm);
        output->pcm = NULL;
    }
    return status;
}
