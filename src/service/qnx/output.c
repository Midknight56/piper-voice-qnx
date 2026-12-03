/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "output.h"

struct pcm_trace_event {
    const char *name;
    uint64_t time_ns;
    size_t frame;
    size_t frames;
    long result;
};

struct qv_pcm_trace {
    size_t submitted;
    size_t period;
    size_t buffer;
    size_t count;
    size_t capacity;
    bool started;
    bool incomplete;
    struct pcm_trace_event *events;
};

struct qv_pcm_history {
    size_t capacity;
    size_t count;
    /* The first sent frames were accepted by the device. The rest wait. */
    size_t sent;
    snd_pcm_uframes_t played;
    uint8_t frames[];
};

static void trace_open(struct qv_output *output)
{
    if (output->pcm_trace_checked)
        return;
    output->pcm_trace_checked = true;
    const char *enabled = getenv("QV_PCM_TRACE");
    if (enabled && strcmp(enabled, "1") == 0)
        output->pcm_trace = calloc(1, sizeof *output->pcm_trace);
}

static void trace_event(struct qv_output *output, const char *name, size_t frames, long result)
{
    struct qv_pcm_trace *trace = output->pcm_trace;
    if (!trace || trace->incomplete)
        return;
    struct timespec time;
    if (clock_gettime(CLOCK_MONOTONIC, &time) != 0) {
        trace->incomplete = true;
        return;
    }
    if (trace->count == trace->capacity) {
        if (trace->capacity > SIZE_MAX / (2 * sizeof *trace->events)) {
            trace->incomplete = true;
            return;
        }
        size_t capacity = trace->capacity ? trace->capacity * 2 : 16;
        struct pcm_trace_event *events = realloc(trace->events, capacity * sizeof *events);
        if (!events) {
            trace->incomplete = true;
            return;
        }
        trace->events = events;
        trace->capacity = capacity;
    }
    trace->events[trace->count++] = (struct pcm_trace_event){
        name, (uint64_t)time.tv_sec * 1000000000u + time.tv_nsec, trace->submitted, frames, result
    };
}

static void trace_xrun(struct qv_output *output, const char *trigger, size_t frames, long result,
                       int status, const snd_pcm_status_t *snapshot, snd_pcm_uframes_t position)
{
    struct qv_pcm_trace *trace = output->pcm_trace;
    if (!trace || trace->incomplete)
        return;

    trace_event(output, trigger, frames, result);
    snd_pcm_sframes_t delay;
    int delay_status = snd_pcm_delay(output->pcm, &delay);

    trace_event(output, "xrun_status", 0, status);
    if (status == 0) {
        trace_event(output, "xrun_pcm_state", 0, snd_pcm_status_get_state(snapshot));
        struct qv_pcm_history *history = output->pcm_history;
        trace_event(output, "xrun_pcm_position", 0, (long)position);
        trace_event(output, "xrun_pcm_written", 0, (long)(history->played + history->sent));
        trace_event(output, "xrun_pcm_available", 0, (long)snd_pcm_status_get_avail(snapshot));
        trace_event(output, "xrun_pcm_delay", 0, (long)snd_pcm_status_get_delay(snapshot));
    }
    trace_event(output, "xrun_delay_status", 0, delay_status);
    if (delay_status == 0)
        trace_event(output, "xrun_delay_frames", 0, (long)delay);
}

static int trace_finish(struct qv_output *output, int status)
{
    struct qv_pcm_trace *trace = output->pcm_trace;
    if (!trace || !trace->started)
        return status;
    /* Write the log after playback so diagnostic I/O cannot interrupt a period. */
    for (size_t i = 0; i < trace->count; ++i) {
        const struct pcm_trace_event *event = &trace->events[i];
        fprintf(stderr, "Speech output pcm trace %s at_ns=%" PRIu64 " frame=%zu frames=%zu result=%ld\n",
                event->name, event->time_ns, event->frame, event->frames, event->result);
    }
    fprintf(stderr, "Speech output pcm trace finish frames=%zu period=%zu buffer=%zu status=%d\n",
            trace->submitted, trace->period, trace->buffer, trace->incomplete ? -EIO : status);
    trace->count = 0;
    trace->submitted = 0;
    trace->started = false;
    trace->incomplete = false;
    return status;
}

static bool direct_pcm(const struct qv_output *output)
{
    return output->device && strcmp(output->device, "hw:0,0") == 0;
}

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

static void free_pcm_samples(struct qv_output *output)
{
    free(output->pcm_samples);
    output->pcm_samples = NULL;
    output->pcm_pending = 0;
    free(output->pcm_history);
    output->pcm_history = NULL;
}

static void close_pcm(struct qv_output *output)
{
    if (output->pcm) {
        snd_pcm_close(output->pcm);
        output->pcm = NULL;
    }
    free_pcm_samples(output);
}

void qv_output_close(struct qv_output *output)
{
    close_pcm(output);
    if (output->pcm_trace) {
        free(output->pcm_trace->events);
        free(output->pcm_trace);
        output->pcm_trace = NULL;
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

static int pcm_status(const char *step, int status)
{
    if (status < 0)
        fprintf(stderr, "Speech output %s: %s (%d)\n", step, snd_strerror(status), status);
    return status;
}

static int open_pcm(struct qv_output *output, unsigned rate)
{
    if (output->pcm && output->pcm_rate == rate)
        return 0;
    bool direct = direct_pcm(output);
    if (output->pcm && direct) {
        int status = snd_pcm_drop(output->pcm);
        if (status == 0)
            status = snd_pcm_hw_free(output->pcm);
        if (status < 0)
            close_pcm(output);
        else
            free_pcm_samples(output);
    } else {
        close_pcm(output);
    }
    snd_pcm_t *pcm = output->pcm;
    if (!pcm) {
        int status = snd_pcm_open(&pcm, output->device, SND_PCM_STREAM_PLAYBACK, SND_PCM_NONBLOCK);
        if (status < 0)
            return pcm_status("open", status);
        output->pcm = pcm;
    }
    unsigned latency = 2 * QV_BLOCK_SAMPLES * 1000000u / rate;
    size_t frame_bytes = direct ? 2 * sizeof(int32_t) : sizeof(int16_t);
    int status = snd_pcm_nonblock(pcm, 1);
    if (status == 0)
        status = snd_pcm_set_params(pcm, direct ? SND_PCM_FORMAT_S32_LE : SND_PCM_FORMAT_S16_LE,
                                    SND_PCM_ACCESS_RW_INTERLEAVED, direct ? 2 : 1, rate,
                                    !direct, latency);
    snd_pcm_uframes_t buffer, period;
    if (status == 0)
        status = snd_pcm_get_params(pcm, &buffer, &period);
    if (status == 0 && (!period || period > rate / 10 || period > buffer ||
        buffer > (SIZE_MAX - sizeof *output->pcm_history) / frame_bytes - 2 * period))
        status = -EINVAL;
    if (status == 0) {
        /* Leave room beyond the device buffer for the next period and for
         * samples whose playback has yet to be confirmed. */
        size_t capacity = buffer + 2 * period;
        output->pcm_samples = calloc(period, frame_bytes);
        output->pcm_history = calloc(1, sizeof *output->pcm_history + capacity * frame_bytes);
        if (!output->pcm_samples || !output->pcm_history)
            status = -ENOMEM;
        else
            output->pcm_history->capacity = capacity;
    }
    if (status < 0) {
        close_pcm(output);
        return pcm_status("format", status);
    }
    output->pcm_rate = rate;
    output->pcm_buffer = buffer;
    output->pcm_period = period;
    output->pcm_frame_bytes = frame_bytes;
    trace_event(output, "configured", period, (long)buffer);
    return 0;
}

static int confirm_played(struct qv_output *output, const char *xrun, size_t frames, long result,
                          bool direct_alert)
{
    struct qv_pcm_history *history = output->pcm_history;
    snd_pcm_status_t *snapshot;
    snd_pcm_status_alloca(&snapshot);
    int status = snd_pcm_status(output->pcm, snapshot);
    snd_pcm_uframes_t position = status == 0 ?
        snd_pcm_status_get_frame_count(output->pcm, snapshot) : 0;
    if (xrun)
        trace_xrun(output, xrun, frames, result, status, snapshot, position);
    else
        trace_event(output, "pcm_position", history->played + history->sent,
                    status == 0 ? (long)position : status);
    if (status < 0)
        return status;
    /* Free space and delay can both look empty at an underrun. Retire only
     * the frames confirmed by the playback position in this prepare cycle. */
    snd_pcm_uframes_t written = history->played + history->sent;
    /* The direct alert path can report up to one period beyond its writes.
     * Keep the next alert block ready without resending submitted frames.
     * Routine speech still requires a position within its writes. */
    if (direct_alert && position > written && position - written <= output->pcm_period)
        position = written;
    if (position < history->played || position > written)
        return -EIO;
    size_t played = position - history->played;
    history->played = position;
    history->sent -= played;
    history->count -= played;
    if (played)
        memmove(history->frames, history->frames + played * output->pcm_frame_bytes,
                history->count * output->pcm_frame_bytes);
    return 0;
}

static int prepare_pcm(struct qv_output *output, size_t remaining)
{
    struct qv_pcm_history *history = output->pcm_history;
    int status = snd_pcm_prepare(output->pcm);
    trace_event(output, "prepare", remaining, status);
    if (status == 0) {
        if (history->sent)
            trace_event(output, "replay", history->sent, 0);
        history->sent = 0;
        history->played = 0;
    }
    return status;
}

static int recover_pcm(struct qv_output *output, const char *xrun, size_t remaining, long result,
                       bool direct_alert)
{
    int status = confirm_played(output, xrun, remaining, result, direct_alert);
    return status < 0 ? status : prepare_pcm(output, remaining);
}

static int submit_pcm(struct qv_output *output, bool direct_alert)
{
    snd_pcm_t *pcm = output->pcm;
    struct qv_pcm_history *history = output->pcm_history;
    const struct timespec wait = {.tv_nsec = 1000000};
    snd_pcm_sframes_t available = 0;
    for (unsigned attempt = 0; history->sent < history->count && attempt < 200; ++attempt) {
        snd_pcm_state_t state = snd_pcm_state(pcm);
        size_t remaining = history->count - history->sent;
        if (state == SND_PCM_STATE_XRUN || state == SND_PCM_STATE_SETUP) {
            /* With nothing sent in this cycle there is nothing to confirm. The
             * stream position may still count the previous cycle until the
             * next prepare, so only prepare. */
            int status = state == SND_PCM_STATE_XRUN && history->sent ?
                recover_pcm(output, "xrun_state", remaining, -EPIPE, direct_alert) :
                (history->sent ? -EIO : prepare_pcm(output, remaining));
            if (status < 0)
                return pcm_status("prepare", status);
            remaining = history->count - history->sent;
        }
        if (remaining > output->pcm_period)
            remaining = output->pcm_period;
        /* Some devices wait inside write even in nonblocking mode. Only
         * submit when the ring has room for the whole write. */
        available = snd_pcm_avail_update(pcm);
        if (available == -EPIPE) {
            int status = recover_pcm(output, "xrun_available", remaining, (long)available, direct_alert);
            if (status < 0)
                return pcm_status("prepare", status);
            continue;
        }
        if (available < (snd_pcm_sframes_t)remaining) {
            if (available < 0 && available != -EAGAIN)
                return pcm_status("available", (int)available);
            nanosleep(&wait, NULL);
            continue;
        }
        snd_pcm_sframes_t wrote = snd_pcm_writei(pcm,
            history->frames + history->sent * output->pcm_frame_bytes, remaining);
        if (wrote >= 0 && (size_t)wrote < remaining)
            trace_event(output, "short_write", remaining, (long)wrote);
        if (wrote > 0) {
            if ((size_t)wrote > remaining)
                return pcm_status("write", -EIO);
            history->sent += (size_t)wrote;
            if (output->pcm_trace)
                output->pcm_trace->submitted += (size_t)wrote;
        } else if (wrote == -EPIPE) {
            int status = recover_pcm(output, "xrun_write", remaining, (long)wrote, direct_alert);
            if (status < 0)
                return pcm_status("prepare", status);
        } else if (wrote == 0 || wrote == -EAGAIN || wrote == -EINTR)
            nanosleep(&wait, NULL);
        else
            return pcm_status("write", (int)wrote);
    }
    if (history->sent == history->count)
        return 0;
    fprintf(stderr, "Speech output write has %ld of %zu frames free in state %s\n",
            (long)available, output->pcm_buffer, snd_pcm_state_name(snd_pcm_state(pcm)));
    return pcm_status("write", -ETIMEDOUT);
}

static int queue_pcm(struct qv_output *output, size_t frames, bool direct_alert)
{
    struct qv_pcm_history *history = output->pcm_history;
    struct qv_pcm_trace *trace = output->pcm_trace;
    if (trace && !trace->started) {
        trace->started = true;
        trace->period = output->pcm_period;
        trace->buffer = output->pcm_buffer;
        trace_event(output, "start", frames, 0);
    }
    if (history->capacity - history->count < frames) {
        int status = confirm_played(output, NULL, 0, 0, false);
        if (status < 0)
            return pcm_status("position", status);
        if (history->capacity - history->count < frames)
            return pcm_status("position", -EIO);
    }
    memcpy(history->frames + history->count * output->pcm_frame_bytes, output->pcm_samples,
           frames * output->pcm_frame_bytes);
    history->count += frames;
    output->pcm_pending = 0;
    return submit_pcm(output, direct_alert);
}

static int write_pcm(struct qv_output *output, const int16_t *samples, size_t count,
                     unsigned rate, bool alert)
{
    trace_open(output);
    int status = open_pcm(output, rate);
    bool direct = direct_pcm(output);
    while (status == 0 && count) {
        size_t room = output->pcm_period - output->pcm_pending;
        size_t copy = count < room ? count : room;
        uint8_t *dest = output->pcm_samples + output->pcm_pending * output->pcm_frame_bytes;
        if (direct) {
            int32_t *stereo = (int32_t *)dest;
            for (size_t i = 0; i < copy; ++i) {
                int32_t sample = (int32_t)samples[i] * 65536;
                stereo[2 * i] = stereo[2 * i + 1] = sample;
            }
        } else {
            memcpy(dest, samples, copy * sizeof *samples);
        }
        output->pcm_pending += copy;
        samples += copy;
        count -= copy;
        if (output->pcm_pending == output->pcm_period)
            status = queue_pcm(output, output->pcm_period, direct && alert);
    }
    if (status < 0)
        close_pcm(output);
    return status;
}

static int drain_pcm(struct qv_output *output, bool direct_alert)
{
    snd_pcm_t *pcm = output->pcm;
    struct qv_pcm_history *history = output->pcm_history;
    const struct timespec wait = {.tv_nsec = 1000000};
    snd_pcm_sframes_t available = 0;
    for (unsigned attempt = 0; history->count && attempt < 200; ++attempt) {
        if (snd_pcm_state(pcm) == SND_PCM_STATE_PREPARED) {
            /* A short utterance or replay may need silence to start. */
            if (history->sent >= output->pcm_buffer)
                return -EIO;
            size_t frames = output->pcm_buffer - history->sent;
            if (frames > output->pcm_period)
                frames = output->pcm_period;
            memset(output->pcm_samples, 0, frames * output->pcm_frame_bytes);
            trace_event(output, "start_padding", frames, 0);
            int status = queue_pcm(output, frames, direct_alert);
            if (status < 0)
                return status;
            continue;
        }
        available = snd_pcm_avail_update(pcm);
        if (available == -EPIPE || snd_pcm_state(pcm) == SND_PCM_STATE_XRUN) {
            int status = confirm_played(output, "xrun_drain", 0, (long)available, direct_alert);
            if (status < 0 || !history->count)
                return status;
            status = prepare_pcm(output, 0);
            if (status == 0)
                status = submit_pcm(output, direct_alert);
            if (status < 0)
                return status;
            continue;
        }
        if (available >= (snd_pcm_sframes_t)output->pcm_buffer) {
            int status = confirm_played(output, NULL, 0, 0, false);
            if (status < 0 || !history->count)
                return status;
        }
        if (available < 0 && available != -EAGAIN)
            return (int)available;
        nanosleep(&wait, NULL);
    }
    if (!history->count)
        return 0;
    fprintf(stderr, "Speech output has %ld of %zu frames free in state %s\n",
            (long)available, output->pcm_buffer, snd_pcm_state_name(snd_pcm_state(pcm)));
    return -ETIMEDOUT;
}

int qv_output_finish(struct qv_output *output, enum qs_end_reason reason, bool keep_stream,
                     bool alert)
{
    if (reason != QS_CUT)
        output->tail_count = 0;
    if (!output->pcm)
        return trace_finish(output, 0);
    /* On the direct stream, the alert can fill the same period as the
     * preceding speech block. No further blocks from the cut job are sent. */
    if (keep_stream && direct_pcm(output))
        return 0;
    bool direct = direct_pcm(output);
    bool direct_alert = alert && direct;
    bool complete = reason == QS_COMPLETE;
    int status = 0;
    if (complete && output->pcm_pending) {
        size_t left = output->pcm_period - output->pcm_pending;
        memset(output->pcm_samples + output->pcm_pending * output->pcm_frame_bytes,
               0, left * output->pcm_frame_bytes);
        status = queue_pcm(output, output->pcm_period, direct_alert);
    }
    output->pcm_pending = 0;
    if (status == 0 && complete)
        status = drain_pcm(output, direct_alert);
    if (status == 0 && (!complete || direct))
        status = snd_pcm_drop(output->pcm);
    if (status == 0 && direct) {
        struct qv_pcm_history *history = output->pcm_history;
        history->count = 0;
        history->sent = 0;
        history->played = 0;
        return trace_finish(output, 0);
    }
    close_pcm(output);
    return trace_finish(output, pcm_status(complete ? "drain" : "drop", status));
}

int qv_output_write(struct qv_output *output, const struct qv_block *block,
                    unsigned rate, unsigned volume, bool fade, bool alert)
{
    int16_t samples[QV_BLOCK_SAMPLES];
    for (unsigned i = 0; i < block->count; ++i)
        samples[i] = (int16_t)((int32_t)block->samples[i] * (int)volume / 100);
    if (fade) {
        qv_fade_out(output->tail, output->tail_count);
        size_t count = block->count < output->tail_count ? block->count : output->tail_count;
        for (size_t i = 0; i < count; ++i) {
            int32_t sum = (int32_t)samples[i] + output->tail[i];
            if (sum > INT16_MAX)
                sum = INT16_MAX;
            if (sum < INT16_MIN)
                sum = INT16_MIN;
            samples[i] = (int16_t)sum;
        }
    }
    int status = output->file != -1 ?
        (rate == output->file_rate ? write_wav(output, samples, block->count) : -EINVAL) :
        write_pcm(output, samples, block->count, rate, alert);
    if (!status) {
        output->tail_count = block->count < QV_FADE_SAMPLES ? block->count : QV_FADE_SAMPLES;
        memcpy(output->tail, samples + block->count - output->tail_count,
               output->tail_count * sizeof *samples);
    }
    return status;
}
