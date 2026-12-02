/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "qspeech.h"

static int fail(int status)
{
    static const char *const errors[] = {
        NULL, "invalid input", "queue full", "access denied",
        "service unavailable", "timed out", "device I/O error", "events lost"
    };
    fprintf(stderr, "speechctl: %s\n", errors[-status]);
    return -status;
}

static int number(const char *text, unsigned max, unsigned *out)
{
    if (!*text || text[strspn(text, "0123456789")])
        return 0;
    errno = 0;
    unsigned long value = strtoul(text, NULL, 10);
    if (errno || value > max)
        return 0;
    *out = (unsigned)value;
    return 1;
}

int main(int argc, char **argv)
{
    if (argc == 2 && !strcmp(argv[1], "stop")) {
        int status = qs_stop();
        return status == QS_OK ? 0 : fail(status);
    }
    if (argc != 3) {
        fputs("Usage: speechctl {say TEXT | alert TEXT | voice NAME | rate N | volume N | wait MS | stop}\n",
              stderr);
        return -QS_INVALID;
    }
    const char *cmd = argv[1];
    const char *value = argv[2];
    int status = QS_INVALID;
    unsigned n;
    if (!strcmp(cmd, "say") || !strcmp(cmd, "alert")) {
        qs_id id;
        status = !strcmp(cmd, "say") ? qs_say(value, &id) : qs_alert(value, &id);
        if (status == QS_OK && printf("%" PRIu64 "\n", id) < 0)
            status = QS_IO;
    } else if (!strcmp(cmd, "voice")) {
        status = qs_set_voice(value);
    } else if (!strcmp(cmd, "rate") && number(value, 200, &n)) {
        status = qs_set_rate(n);
    } else if (!strcmp(cmd, "volume") && number(value, 100, &n)) {
        status = qs_set_volume(n);
    } else if (!strcmp(cmd, "wait")) {
        if (!strcmp(value, "-1"))
            status = qs_wait_idle(-1);
        else if (number(value, INT_MAX, &n))
            status = qs_wait_idle((int)n);
    }
    return status == QS_OK ? 0 : fail(status);
}
