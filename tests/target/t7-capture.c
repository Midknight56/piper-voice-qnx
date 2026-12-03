/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

FILE *fopen64(const char *path, const char *mode)
{
    FILE *(*open_stream)(const char *, const char *) = dlsym(RTLD_NEXT, "fopen64");
    if (!open_stream) {
        errno = EIO;
        return NULL;
    }
    FILE *stream = open_stream(path, mode);
    const char *capture = getenv("QV_T7_CAPTURE");
    /* Make only the test capture visible as each batch of samples is written. */
    if (stream && capture && strcmp(path, capture) == 0 &&
        setvbuf(stream, NULL, _IONBF, 0) != 0) {
        fclose(stream);
        errno = EIO;
        return NULL;
    }
    return stream;
}
