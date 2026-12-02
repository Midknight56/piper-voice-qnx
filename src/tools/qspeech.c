/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "qspeech.h"

static int result(int error)
{
    switch (error) {
    case EINVAL: case EILSEQ: case EMSGSIZE: return QS_INVALID;
    case ENOSPC: return QS_FULL;
    case EACCES: case EPERM: return QS_DENIED;
    case ENOENT: case ENODEV: case ENOTCONN: return QS_UNAVAILABLE;
    case ETIMEDOUT: return QS_TIMEOUT;
    case EOVERFLOW: return QS_OVERFLOW;
    default: return QS_IO;
    }
}

static int write_once(int fd, const char *text, size_t size)
{
    ssize_t n = write(fd, text, size);
    if (n < 0)
        return result(errno);
    return (size_t)n == size ? QS_OK : QS_IO;
}

static int decimal(const char **cursor, const char *end, uint64_t *out)
{
    const char *p = *cursor;
    if (p == end || *p < '0' || *p > '9')
        return 0;
    uint64_t value = 0;
    do {
        unsigned digit = (unsigned)(*p - '0');
        if (value > (UINT64_MAX - digit) / 10)
            return 0;
        value = value * 10 + digit;
        ++p;
    } while (p != end && *p >= '0' && *p <= '9');
    *cursor = p;
    *out = value;
    return 1;
}

static int submit(const char *path, const char *text, qs_id *id_out)
{
    if (!text)
        return QS_INVALID;
    size_t size = strnlen(text, QS_TEXT_MAX + 2);
    size_t len = size;
    if (len && text[len - 1] == '\n')
        --len;
    if (!len || len > QS_TEXT_MAX || memchr(text, '\n', len) || memchr(text, '\r', len))
        return QS_INVALID;

    int fd = open(path, O_RDWR | O_CLOEXEC);
    if (fd == -1)
        return result(errno);
    int status = write_once(fd, text, size);
    if (status == QS_OK) {
        char line[32];
        ssize_t n = read(fd, line, sizeof line);
        if (n < 0) {
            status = result(errno);
        } else {
            const char *p = line;
            const char *end = line + n;
            uint64_t id;
            if (!decimal(&p, end, &id) || !id || end - p != 1 || *p != '\n')
                status = QS_IO;
            else if (id_out)
                *id_out = id;
        }
    }
    close(fd);
    return status;
}

int qs_say(const char *text, qs_id *id_out)
{
    return submit(QS_SAY_PATH, text, id_out);
}

int qs_alert(const char *text, qs_id *id_out)
{
    return submit(QS_ALERT_PATH, text, id_out);
}

static int control(const char *line)
{
    int fd = open(QS_CTL_PATH, O_WRONLY | O_CLOEXEC);
    if (fd == -1)
        return result(errno);
    int status = write_once(fd, line, strlen(line));
    close(fd);
    return status;
}

int qs_stop(void)
{
    return control("stop\n");
}

int qs_set_voice(const char *name)
{
    const char allowed[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-";
    if (!name)
        return QS_INVALID;
    size_t len = strnlen(name, QS_VOICE_MAX + 1);
    if (!len || len > QS_VOICE_MAX || strspn(name, allowed) != len ||
        !strcmp(name, ".") || !strcmp(name, ".."))
        return QS_INVALID;
    char line[QS_VOICE_MAX + sizeof "voice \n"];
    snprintf(line, sizeof line, "voice %s\n", name);
    return control(line);
}

int qs_set_rate(unsigned percent)
{
    if (percent < 50 || percent > 200)
        return QS_INVALID;
    char line[sizeof "rate 200\n"];
    snprintf(line, sizeof line, "rate %u\n", percent);
    return control(line);
}

int qs_set_volume(unsigned percent)
{
    if (percent > 100)
        return QS_INVALID;
    char line[sizeof "volume 100\n"];
    snprintf(line, sizeof line, "volume %u\n", percent);
    return control(line);
}

static int64_t monotonic_ns(void)
{
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now) == -1)
        return -1;
    return (int64_t)now.tv_sec * 1000000000 + now.tv_nsec;
}

int qs_wait_idle(int timeout_ms)
{
    if (timeout_ms < -1)
        return QS_INVALID;
    int64_t deadline = monotonic_ns();
    if (deadline < 0)
        return QS_IO;
    deadline += (int64_t)timeout_ms * 1000000;
    for (;;) {
        int fd = open(QS_CTL_PATH, O_RDONLY | O_CLOEXEC);
        if (fd == -1)
            return result(errno);
        char state[96];
        ssize_t n = read(fd, state, sizeof state);
        int error = errno;
        close(fd);
        if (n < 0)
            return result(error);
        if (n < 7 || state[n - 1] != '\n')
            return QS_IO;
        if (!memcmp(state, "idle=1 ", 7))
            return QS_OK;
        if (memcmp(state, "idle=0 ", 7))
            return QS_IO;
        if (timeout_ms == 0)
            return QS_TIMEOUT;
        long delay = 10000000;
        if (timeout_ms > 0) {
            int64_t now = monotonic_ns();
            if (now < 0)
                return QS_IO;
            int64_t remaining = deadline - now;
            if (remaining <= 0)
                return QS_TIMEOUT;
            if (remaining < delay)
                delay = (long)remaining;
        }
        struct timespec pause = {0, delay};
        nanosleep(&pause, NULL);
    }
}

int qs_read_event(int fd, struct qs_event *event_out, int timeout_ms)
{
    if (!event_out || timeout_ms < -1)
        return QS_INVALID;
    struct pollfd poll_fd = { .fd = fd, .events = POLLIN };
    if (fd < 0)
        return QS_IO;
    int ready = poll(&poll_fd, 1, timeout_ms);
    if (ready == 0)
        return QS_TIMEOUT;
    if (ready < 0)
        return result(errno);
    if (!(poll_fd.revents & POLLIN))
        return QS_IO;

    char line[64];
    ssize_t n = read(fd, line, sizeof line);
    if (n < 0)
        return errno == EAGAIN ? QS_TIMEOUT : result(errno);
    const char *p = line;
    const char *end = line + n;
    uint64_t kind, id, reason;
    if (!decimal(&p, end, &kind) || p == end || *p++ != ' ' ||
        !decimal(&p, end, &id) || p == end || *p++ != ' ' ||
        !decimal(&p, end, &reason) || end - p != 1 || *p != '\n' ||
        kind < QS_STARTED || kind > QS_ENGINE_DOWN ||
        ((kind == QS_STARTED || kind == QS_ENDED) != (id != 0)) ||
        (kind == QS_ENDED ? reason < QS_COMPLETE || reason > QS_FAILED : reason != QS_NONE))
        return QS_IO;
    *event_out = (struct qs_event){id, (uint32_t)kind, (uint32_t)reason};
    return QS_OK;
}
