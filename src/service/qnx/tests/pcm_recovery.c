/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "output.h"

enum { PERIOD = 4, BUFFER = 4 * PERIOD, CAPTURE = 128 };

static struct fake_pcm {
    snd_pcm_state_t state;
    unsigned latency;
    unsigned channels;
    unsigned prepares;
    unsigned status_reads;
    unsigned start_threshold;
    size_t played;
    size_t queued;
    bool draining;
    bool avail_xrun;
    bool break_short_write;
    bool write_xrun;
    size_t underrun_advance;
    int16_t queue[BUFFER];
} device;
static int16_t capture[CAPTURE];
static size_t captured;

static void play(snd_pcm_t *pcm, size_t frames)
{
    assert(frames <= pcm->queued && captured + frames <= CAPTURE);
    memcpy(capture + captured, pcm->queue, frames * sizeof *capture);
    captured += frames;
    pcm->played += frames;
    pcm->queued -= frames;
    memmove(pcm->queue, pcm->queue + frames, pcm->queued * sizeof *pcm->queue);
}

int snd_pcm_open(snd_pcm_t **pcm, const char *name, int stream, int flags)
{
    assert(strcmp(name, "hw:0,0") == 0 || strcmp(name, "default") == 0);
    assert(stream == SND_PCM_STREAM_PLAYBACK && flags == SND_PCM_NONBLOCK);
    *pcm = &device;
    return 0;
}

int snd_pcm_close(snd_pcm_t *pcm)
{
    return snd_pcm_drop(pcm);
}

int snd_pcm_drop(snd_pcm_t *pcm)
{
    pcm->queued = pcm->played = 0;
    pcm->state = SND_PCM_STATE_SETUP;
    return 0;
}

int snd_pcm_hw_free(snd_pcm_t *pcm)
{
    assert(pcm->state == SND_PCM_STATE_SETUP);
    return 0;
}

int snd_pcm_nonblock(snd_pcm_t *pcm, int enabled)
{
    assert(pcm == &device && enabled == 1);
    return 0;
}

int snd_pcm_set_params(snd_pcm_t *pcm, int format, int access, unsigned channels,
                       unsigned rate, int resample, unsigned latency)
{
    assert(access == SND_PCM_ACCESS_RW_INTERLEAVED && rate);
    assert(channels == 1 || channels == 2);
    assert(resample == (channels == 1));
    assert(format == (channels == 1 ? SND_PCM_FORMAT_S16_LE : SND_PCM_FORMAT_S32_LE));
    pcm->channels = channels;
    pcm->latency = latency;
    pcm->state = SND_PCM_STATE_PREPARED;
    return 0;
}

int snd_pcm_get_params(snd_pcm_t *pcm, snd_pcm_uframes_t *buffer, snd_pcm_uframes_t *period)
{
    assert(pcm == &device);
    *buffer = BUFFER;
    *period = PERIOD;
    return 0;
}

snd_pcm_state_t snd_pcm_state(snd_pcm_t *pcm)
{
    return pcm->state;
}

const char *snd_pcm_state_name(snd_pcm_state_t state)
{
    (void)state;
    return "fake";
}

int snd_pcm_prepare(snd_pcm_t *pcm)
{
    ++pcm->prepares;
    snd_pcm_drop(pcm);
    pcm->state = SND_PCM_STATE_PREPARED;
    return 0;
}

snd_pcm_sframes_t snd_pcm_avail_update(snd_pcm_t *pcm)
{
    if (pcm->avail_xrun) {
        pcm->avail_xrun = false;
        pcm->state = SND_PCM_STATE_XRUN;
        return -EPIPE;
    }
    if (pcm->state == SND_PCM_STATE_XRUN)
        return BUFFER;
    if (pcm->state == SND_PCM_STATE_RUNNING &&
        (pcm->draining || pcm->queued == BUFFER)) {
        size_t frames = pcm->queued < PERIOD ? pcm->queued : PERIOD;
        play(pcm, frames);
        if (!pcm->queued)
            pcm->state = SND_PCM_STATE_XRUN;
    }
    return BUFFER - pcm->queued;
}

snd_pcm_sframes_t snd_pcm_writei(snd_pcm_t *pcm, const void *samples, snd_pcm_uframes_t frames)
{
    if (pcm->write_xrun) {
        pcm->write_xrun = false;
        play(pcm, 1);
        pcm->state = SND_PCM_STATE_XRUN;
        return -EPIPE;
    }
    if (pcm->state == SND_PCM_STATE_XRUN)
        return -EPIPE;
    if (pcm->break_short_write) {
        assert(frames == PERIOD);
        frames = PERIOD / 2;
        pcm->break_short_write = false;
        pcm->write_xrun = true;
    }
    assert(frames && frames <= BUFFER - pcm->queued);
    for (size_t i = 0; i < frames; ++i) {
        if (pcm->channels == 2) {
            const int32_t *stereo = samples;
            assert(stereo[2 * i] == stereo[2 * i + 1]);
            pcm->queue[pcm->queued++] = (int16_t)(stereo[2 * i] / 65536);
        } else {
            const int16_t *mono = samples;
            pcm->queue[pcm->queued++] = mono[i];
        }
    }
    if (pcm->queued >= pcm->start_threshold)
        pcm->state = SND_PCM_STATE_RUNNING;
    return (snd_pcm_sframes_t)frames;
}

int snd_pcm_status(snd_pcm_t *pcm, snd_pcm_status_t *status)
{
    ++pcm->status_reads;
    size_t position = pcm->played;
    if (pcm->state == SND_PCM_STATE_XRUN)
        position += pcm->underrun_advance;
    *status = (snd_pcm_status_t){pcm->state, position,
        pcm->state == SND_PCM_STATE_XRUN ? BUFFER : BUFFER - pcm->queued};
    return 0;
}

snd_pcm_state_t snd_pcm_status_get_state(const snd_pcm_status_t *status)
{
    return status->state;
}

snd_pcm_uframes_t snd_pcm_status_get_frame_count(const snd_pcm_t *pcm,
                                               const snd_pcm_status_t *status)
{
    assert(pcm == &device);
    return status->played;
}

snd_pcm_uframes_t snd_pcm_status_get_avail(const snd_pcm_status_t *status)
{
    return status->available;
}

snd_pcm_sframes_t snd_pcm_status_get_delay(const snd_pcm_status_t *status)
{
    return BUFFER - status->available;
}

int snd_pcm_delay(snd_pcm_t *pcm, snd_pcm_sframes_t *delay)
{
    *delay = pcm->state == SND_PCM_STATE_XRUN ? 0 : (snd_pcm_sframes_t)pcm->queued;
    return 0;
}

const char *snd_strerror(int status)
{
    return strerror(-status);
}

static struct qv_output start(const char *name)
{
    device = (struct fake_pcm){.start_threshold = 2 * PERIOD};
    captured = 0;
    return (struct qv_output){.file = -1, .device = name};
}

static void write_frames(struct qv_output *output, int first, unsigned count, unsigned rate)
{
    struct qv_block block = {.count = count};
    assert(count <= QV_BLOCK_SAMPLES);
    for (unsigned i = 0; i < count; ++i)
        block.samples[i] = (int16_t)(first + (int)i);
    assert(qv_output_write(output, &block, rate, 100, false, false) == 0);
}

static void expect_frames(const char *name, int first, size_t count)
{
    for (size_t i = 0; i < count; ++i) {
        int expected = first + (int)i;
        if (i >= captured || capture[i] != expected) {
            fprintf(stderr, "FAIL %s: frame %zu expected %d, got %d (%zu captured)\n",
                    name, i, expected, i < captured ? capture[i] : -1, captured);
            exit(EXIT_FAILURE);
        }
    }
    for (size_t i = count; i < captured; ++i)
        assert(capture[i] == 0);
    printf("PASS %s: %zu speech frames once in order\n", name, count);
}

static void finish(struct qv_output *output)
{
    device.draining = true;
    assert(qv_output_finish(output, QS_COMPLETE, false, false) == 0);
    qv_output_close(output);
}

static void recover_on_state(void)
{
    struct qv_output output = start("hw:0,0");
    write_frames(&output, 1, 8, QV_DEFAULT_RATE);
    play(&device, 4);
    device.state = SND_PCM_STATE_XRUN;
    write_frames(&output, 9, 4, QV_DEFAULT_RATE);
    /* Lose the same queued audio again before any of it has played. */
    device.state = SND_PCM_STATE_XRUN;
    write_frames(&output, 13, 4, QV_DEFAULT_RATE);
    finish(&output);
    expect_frames("repeated underrun on write", 1, 16);
    assert(device.prepares == 2);
}

static void recover_on_avail(void)
{
    struct qv_output output = start("default");
    write_frames(&output, 1, 8, QV_DEFAULT_RATE);
    play(&device, 4);
    device.avail_xrun = true;
    write_frames(&output, 9, 4, QV_DEFAULT_RATE);
    finish(&output);
    expect_frames("underrun reported by available space", 1, 12);
}

static void recover_on_short_write(void)
{
    struct qv_output output = start("hw:0,0");
    write_frames(&output, 1, 8, QV_DEFAULT_RATE);
    play(&device, 7);
    device.break_short_write = true;
    write_frames(&output, 9, 8, QV_DEFAULT_RATE);
    finish(&output);
    expect_frames("underrun after a short write", 1, 16);
}

static void recover_on_drain(void)
{
    struct qv_output output = start("default");
    write_frames(&output, 1, 8, QV_DEFAULT_RATE);
    play(&device, 7);
    device.avail_xrun = true;
    finish(&output);
    expect_frames("underrun while draining", 1, 8);
}

static void recover_near_start_threshold(void)
{
    struct qv_output output = start("hw:0,0");
    device.start_threshold = BUFFER;
    write_frames(&output, 1, BUFFER, QV_DEFAULT_RATE);
    play(&device, 1);
    device.avail_xrun = true;
    finish(&output);
    expect_frames("replay needs less than one period of start padding", 1, BUFFER);
}

static void steady_playback(void)
{
    struct qv_output output = start("default");
    write_frames(&output, 1, 77, QV_DEFAULT_RATE);
    finish(&output);
    expect_frames("steady playback and final padding", 1, 77);
    assert(device.prepares == 0);
}

static void alert_and_stop(void)
{
    struct qv_output output = start("hw:0,0");
    write_frames(&output, 1, 6, QV_DEFAULT_RATE);
    assert(qv_output_finish(&output, QS_CUT, true, false) == 0);
    write_frames(&output, 7, 2, QV_DEFAULT_RATE);
    assert(device.latency == 2 * QV_BLOCK_SAMPLES * 1000000u / QV_DEFAULT_RATE);
    assert(device.status_reads == 0 && device.prepares == 0 && device.queued == 8);
    finish(&output);
    expect_frames("direct speech and alert share a period", 1, 8);
    write_frames(&output, 90, 4, QV_DEFAULT_RATE);
    assert(qv_output_finish(&output, QS_STOPPED, false, false) == 0);
    write_frames(&output, 9, 2, 48000);
    finish(&output);
    expect_frames("stop discards queued speech before a rate change", 1, 10);
}

static void alert_after_reported_advance(void)
{
    struct qv_output output = start("hw:0,0");
    device.start_threshold = BUFFER;
    device.underrun_advance = PERIOD - 1;
    write_frames(&output, 1, 6, QV_DEFAULT_RATE);
    assert(qv_output_finish(&output, QS_CUT, true, false) == 0);
    write_frames(&output, 7, 2, QV_DEFAULT_RATE);
    device.draining = true;
    int status = qv_output_finish(&output, QS_COMPLETE, false, true);
    if (status < 0) {
        fprintf(stderr, "FAIL alert completion after position advanced past its writes: %d\n", status);
        exit(EXIT_FAILURE);
    }
    qv_output_close(&output);
    expect_frames("alert completion after position advanced past its writes", 1, 8);
}

static void alert_write_after_reported_advance(void)
{
    struct qv_output output = start("hw:0,0");
    write_frames(&output, 1, 8, QV_DEFAULT_RATE);
    play(&device, 8);
    device.state = SND_PCM_STATE_XRUN;
    device.underrun_advance = PERIOD - 1;
    struct qv_block block = {.count = PERIOD, .samples = {9, 10, 11, 12}};
    int status = qv_output_write(&output, &block, QV_DEFAULT_RATE, 100, false, true);
    if (status < 0) {
        fprintf(stderr, "FAIL alert write after position advanced past its writes: %d\n", status);
        exit(EXIT_FAILURE);
    }
    device.draining = true;
    assert(qv_output_finish(&output, QS_COMPLETE, false, true) == 0);
    qv_output_close(&output);
    expect_frames("alert write after position advanced past its writes", 1, 12);
}

static void next_utterance_after_idle_underrun(void)
{
    struct qv_output output = start("hw:0,0");
    write_frames(&output, 1, 8, QV_DEFAULT_RATE);
    device.draining = true;
    assert(qv_output_finish(&output, QS_COMPLETE, false, true) == 0);
    device.draining = false;
    /* The stream ran dry after the last utterance. Its position still counts
     * the frames of that cycle until the next prepare. */
    device.state = SND_PCM_STATE_XRUN;
    device.played = 8;
    struct qv_block block = {.count = 8, .samples = {9, 10, 11, 12, 13, 14, 15, 16}};
    int status = qv_output_write(&output, &block, QV_DEFAULT_RATE, 100, false, true);
    if (status < 0) {
        fprintf(stderr, "FAIL next utterance after an idle underrun: %d\n", status);
        exit(EXIT_FAILURE);
    }
    device.draining = true;
    assert(qv_output_finish(&output, QS_COMPLETE, false, true) == 0);
    qv_output_close(&output);
    expect_frames("next utterance after an idle underrun", 1, 16);
}

int main(void)
{
    setvbuf(stdout, NULL, _IONBF, 0);
    recover_on_state();
    recover_on_avail();
    recover_on_short_write();
    recover_on_drain();
    recover_near_start_threshold();
    steady_playback();
    alert_and_stop();
    alert_after_reported_advance();
    alert_write_after_reported_advance();
    next_utterance_after_idle_underrun();
    return 0;
}
